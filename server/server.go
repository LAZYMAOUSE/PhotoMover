package main

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	tmpName     = ".photo-mover-tmp"
	spaceMargin = 200 << 20
	idleTimeout = 90 * time.Second
	maxFiles    = 64
)

type part struct {
	path, sha string
	size      int64
}

type session struct {
	parts map[int]part
	last  time.Time
}

type server struct {
	mu       sync.Mutex // 保護 dir / code / sessions / 統計
	dir      string
	code     string
	sessions map[string]*session
	count    int
	bytes    int64

	commitMu sync.Mutex // 一次只讓一張照片決定檔名
	log      func(format string, a ...any)
}

func newServer(dir, code string) *server {
	return &server{dir: dir, code: code, sessions: map[string]*session{}, log: func(string, ...any) {}}
}

func (s *server) settings() (dir, code string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.dir, s.code
}

func (s *server) handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /hello", func(w http.ResponseWriter, r *http.Request) {
		host, _ := os.Hostname()
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(map[string]any{"app": "photo-mover", "v": 1, "name": host})
	})
	mux.HandleFunc("GET /check", s.check)
	mux.HandleFunc("PUT /upload", s.upload)
	mux.HandleFunc("POST /commit", s.commit)
	return mux
}

func sign(code string, fields ...string) string {
	m := hmac.New(sha256.New, []byte(code))
	io.WriteString(m, strings.Join(fields, "\n"))
	return hex.EncodeToString(m.Sum(nil))
}

func shaHex(b []byte) string {
	h := sha256.Sum256(b)
	return hex.EncodeToString(h[:])
}

func (s *server) authorized(r *http.Request, bodySHA string) bool {
	_, code := s.settings()
	nonce := r.Header.Get("X-Nonce")
	want := sign(code, "req", r.Method, r.URL.RequestURI(), nonce, bodySHA)
	if len(nonce) >= 16 && hmac.Equal([]byte(want), []byte(strings.ToLower(r.Header.Get("X-Auth")))) {
		return true
	}
	time.Sleep(400 * time.Millisecond) // 拖慢亂猜配對碼
	return false
}

// reply 的內容也用配對碼簽名，手機才能確定「已存好」真的是這台電腦說的。
func (s *server) reply(w http.ResponseWriter, r *http.Request, status int, v any) {
	_, code := s.settings()
	body, _ := json.Marshal(v)
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Content-Length", strconv.Itoa(len(body)))
	w.Header().Set("X-Auth", sign(code, "res", r.Header.Get("X-Nonce"), strconv.Itoa(status), shaHex(body)))
	w.WriteHeader(status)
	w.Write(body)
}

func (s *server) fail(w http.ResponseWriter, r *http.Request, status int, msg string) {
	s.log("✗ %s", msg)
	s.reply(w, r, status, map[string]string{"error": msg})
}

func dirOK(dir string) bool {
	st, err := os.Stat(dir)
	return err == nil && st.IsDir()
}

func (s *server) check(w http.ResponseWriter, r *http.Request) {
	if !s.authorized(r, shaHex(nil)) {
		s.fail(w, r, http.StatusUnauthorized, "配對碼不正確")
		return
	}
	dir, _ := s.settings()
	if !dirOK(dir) {
		s.fail(w, r, http.StatusServiceUnavailable, "電腦上的資料夾不存在："+dir)
		return
	}
	free, err := freeSpace(dir)
	if err != nil {
		free = -1
	}
	host, _ := os.Hostname()
	s.reply(w, r, 200, map[string]any{"name": host, "folder": dir, "free": free})
}

var sessionRE = regexp.MustCompile(`^[A-Za-z0-9-]{8,64}$`)
var shaRE = regexp.MustCompile(`^[0-9a-f]{64}$`)

// deadlineReader 每讀到資料就延長期限：大影片不限時，但斷線的連線會被收掉。
type deadlineReader struct {
	r  io.Reader
	rc *http.ResponseController
}

func (d deadlineReader) Read(p []byte) (int, error) {
	d.rc.SetReadDeadline(time.Now().Add(idleTimeout))
	return d.r.Read(p)
}

func (s *server) upload(w http.ResponseWriter, r *http.Request) {
	wantSHA := strings.ToLower(r.Header.Get("X-SHA256"))
	if !s.authorized(r, wantSHA) {
		s.fail(w, r, http.StatusUnauthorized, "配對碼不正確")
		return
	}
	sid := r.URL.Query().Get("s")
	idx, err := strconv.Atoi(r.URL.Query().Get("i"))
	if !sessionRE.MatchString(sid) || err != nil || idx < 0 || idx >= maxFiles || !shaRE.MatchString(wantSHA) || r.ContentLength == 0 {
		s.fail(w, r, http.StatusBadRequest, "上傳參數不正確")
		return
	}
	dir, _ := s.settings()
	if !dirOK(dir) {
		s.fail(w, r, http.StatusServiceUnavailable, "電腦上的資料夾不存在："+dir)
		return
	}
	if free, err := freeSpace(dir); err == nil && free < max(r.ContentLength, 0)+spaceMargin {
		s.fail(w, r, http.StatusInsufficientStorage, "電腦磁碟空間不足")
		return
	}
	got, err := s.receive(w, r, dir)
	if err != nil {
		s.fail(w, r, http.StatusInternalServerError, "寫入失敗："+err.Error())
		return
	}
	// 分段上傳時不會有 Content-Length（-1），完整與否由 SHA-256 判斷
	if got.size == 0 || (r.ContentLength > 0 && got.size != r.ContentLength) || got.sha != wantSHA {
		os.Remove(got.path)
		s.fail(w, r, http.StatusUnprocessableEntity, "收到的檔案與手機上的不一致")
		return
	}

	s.mu.Lock()
	se := s.sessions[sid]
	if se == nil {
		se = &session{parts: map[int]part{}}
		s.sessions[sid] = se
	}
	old, replaced := se.parts[idx]
	se.parts[idx] = got
	se.last = time.Now()
	s.mu.Unlock()
	if replaced {
		os.Remove(old.path)
	}
	s.reply(w, r, 200, map[string]any{"sha256": got.sha, "size": got.size})
}

func (s *server) receive(w http.ResponseWriter, r *http.Request, dir string) (p part, err error) {
	tmp := filepath.Join(dir, tmpName)
	if err = os.Mkdir(tmp, 0o755); err != nil && !errors.Is(err, fs.ErrExist) {
		return p, err
	}
	hideDir(tmp)
	f, err := os.CreateTemp(tmp, "*.part")
	if err != nil {
		return p, err
	}
	defer func() {
		if e := f.Close(); err == nil {
			err = e
		}
		if err != nil {
			os.Remove(f.Name())
		}
	}()
	h := sha256.New()
	rc := http.NewResponseController(w)
	n, err := io.CopyBuffer(io.MultiWriter(f, h), deadlineReader{r.Body, rc}, make([]byte, 1<<20))
	if err != nil {
		return p, err
	}
	rc.SetReadDeadline(time.Time{})
	if err = f.Sync(); err != nil {
		return p, err
	}
	return part{f.Name(), hex.EncodeToString(h.Sum(nil)), n}, nil
}

type commitReq struct {
	Session string `json:"session"`
	Stem    string `json:"stem"`
	MTime   int64  `json:"mtime"` // 拍攝時間，Unix 毫秒
	Files   []struct {
		Name   string `json:"name"`
		SHA256 string `json:"sha256"`
		Size   int64  `json:"size"`
	} `json:"files"`
}

type savedFile struct {
	Name   string `json:"name"`
	SHA256 string `json:"sha256"`
	Size   int64  `json:"size"`
}

func (s *server) commit(w http.ResponseWriter, r *http.Request) {
	body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, 1<<20))
	if err != nil || !s.authorized(r, shaHex(body)) {
		s.fail(w, r, http.StatusUnauthorized, "配對碼不正確")
		return
	}
	var req commitReq
	if json.Unmarshal(body, &req) != nil || len(req.Files) == 0 || len(req.Files) > maxFiles {
		s.fail(w, r, http.StatusBadRequest, "存檔參數不正確")
		return
	}
	s.mu.Lock()
	se := s.sessions[req.Session]
	delete(s.sessions, req.Session)
	dir := s.dir
	s.mu.Unlock()
	if se == nil {
		s.fail(w, r, http.StatusConflict, "找不到已上傳的檔案，請重新傳送")
		return
	}
	defer func() { // 成功時已改名搬走，這裡只會清掉沒用到的暫存檔
		for _, p := range se.parts {
			os.Remove(p.path)
		}
	}()
	names := make([]string, len(req.Files))
	parts := make([]part, len(req.Files))
	for i, f := range req.Files {
		p, ok := se.parts[i]
		if !ok || p.sha != f.SHA256 || p.size != f.Size {
			s.fail(w, r, http.StatusConflict, "已上傳的檔案不完整，請重新傳送")
			return
		}
		names[i], parts[i] = f.Name, p
	}

	saved, dup, err := s.store(dir, req.Stem, names, parts, time.UnixMilli(req.MTime))
	if err != nil {
		s.fail(w, r, http.StatusInternalServerError, "存檔失敗："+err.Error())
		return
	}
	s.mu.Lock()
	s.count++
	for _, f := range saved {
		s.bytes += f.Size
	}
	n := s.count
	s.mu.Unlock()
	list := make([]string, len(saved))
	for i, f := range saved {
		list[i] = f.Name
	}
	note := ""
	if dup {
		note = "（電腦已有相同檔案）"
	}
	s.log("✓ %d  %s%s", n, strings.Join(list, "  "), note)
	s.reply(w, r, 200, map[string]any{"files": saved, "duplicate": dup})
}

func hashFile(path string) (string, int64, error) {
	f, err := os.Open(path)
	if err != nil {
		return "", 0, err
	}
	defer f.Close()
	h := sha256.New()
	n, err := io.CopyBuffer(struct{ io.Writer }{h}, struct{ io.Reader }{f}, make([]byte, 1<<20))
	return hex.EncodeToString(h.Sum(nil)), n, err
}

// store 絕不覆寫既有檔案：同名同內容就沿用，同名不同內容就整組換編號。
// 最後從正式位置重新讀檔計算雜湊，這個結果才是手機刪除照片的依據。
func (s *server) store(dir, stem string, names []string, parts []part, mtime time.Time) (saved []savedFile, dup bool, err error) {
	s.commitMu.Lock()
	defer s.commitMu.Unlock()

	var final []string
	var exists []bool
search:
	for k := 1; ; k++ {
		if k > 100000 {
			return nil, false, errors.New("找不到可用的檔名")
		}
		final = groupNames(stem, names, k)
		exists = make([]bool, len(final))
		for i, n := range final {
			p := filepath.Join(dir, n)
			st, e := os.Lstat(p)
			if errors.Is(e, fs.ErrNotExist) {
				continue
			}
			if e != nil {
				return nil, false, e
			}
			if !st.Mode().IsRegular() || st.Size() != parts[i].size {
				continue search
			}
			sha, _, e := hashFile(p)
			if e != nil {
				return nil, false, e
			}
			if sha != parts[i].sha {
				continue search
			}
			exists[i] = true
		}
		break
	}

	var created []string
	defer func() {
		if err != nil { // 只清掉這次剛建立的檔案；手機上的原檔還在
			for _, p := range created {
				os.Remove(p)
			}
		}
	}()
	dup = true
	for i, n := range final {
		p := filepath.Join(dir, n)
		if !exists[i] {
			dup = false
			if mtime.Unix() > 0 {
				os.Chtimes(parts[i].path, mtime, mtime)
			}
			if err = os.Rename(parts[i].path, p); err != nil {
				return nil, false, err
			}
			os.Chmod(p, 0o644)
			created = append(created, p)
		}
	}
	if err = syncDir(dir); err != nil {
		return nil, false, err
	}
	for i, n := range final {
		sha, size, e := hashFile(filepath.Join(dir, n))
		if e != nil {
			return nil, false, e
		}
		if sha != parts[i].sha || size != parts[i].size {
			return nil, false, fmt.Errorf("%s 存檔後驗證不一致", n)
		}
		saved = append(saved, savedFile{n, sha, size})
	}
	return saved, dup, nil
}

// expire 清掉手機中途離開後留下的暫存檔。
func (s *server) expire(age time.Duration) {
	s.mu.Lock()
	defer s.mu.Unlock()
	for id, se := range s.sessions {
		if time.Since(se.last) > age {
			for _, p := range se.parts {
				os.Remove(p.path)
			}
			delete(s.sessions, id)
		}
	}
}

func cleanTmp(dir string) {
	tmp := filepath.Join(dir, tmpName)
	files, _ := filepath.Glob(filepath.Join(tmp, "*.part"))
	for _, f := range files {
		os.Remove(f)
	}
	os.Remove(tmp) // 只有空資料夾才刪得掉
}
