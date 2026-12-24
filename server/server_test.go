package main

import (
	"bytes"
	"crypto/rand"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

const testCode = "ABCD2345"

type phone struct {
	t    *testing.T
	url  string
	code string
	n    int
}

func (p *phone) do(method, uri string, body []byte, sha string) (int, map[string]any) {
	p.t.Helper()
	p.n++
	nonce := fmt.Sprintf("nonce-%016d", p.n)
	req, _ := http.NewRequest(method, p.url+uri, bytes.NewReader(body))
	req.Header.Set("X-Nonce", nonce)
	req.Header.Set("X-SHA256", sha)
	req.Header.Set("X-Auth", sign(p.code, "req", method, uri, nonce, sha))
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		p.t.Fatal(err)
	}
	defer res.Body.Close()
	b, _ := io.ReadAll(res.Body)
	if p.code == testCode && res.Header.Get("X-Auth") != sign(testCode, "res", nonce, fmt.Sprint(res.StatusCode), shaHex(b)) {
		p.t.Fatal("回應簽名錯誤")
	}
	var v map[string]any
	json.Unmarshal(b, &v)
	return res.StatusCode, v
}

func (p *phone) send(stem string, files map[string][]byte, order ...string) (int, map[string]any) {
	p.t.Helper()
	p.n++
	sid := fmt.Sprintf("session-%d", p.n)
	var list []map[string]any
	for i, name := range order {
		b := files[name]
		if st, v := p.do("PUT", fmt.Sprintf("/upload?s=%s&i=%d", sid, i), b, shaHex(b)); st != 200 {
			p.t.Fatal(st, v)
		}
		list = append(list, map[string]any{"name": name, "sha256": shaHex(b), "size": len(b)})
	}
	body, _ := json.Marshal(map[string]any{"session": sid, "stem": stem, "mtime": 1700000000123, "files": list})
	return p.do("POST", "/commit", body, shaHex(body))
}

func setup(t *testing.T) (*phone, *server, string) {
	dir := t.TempDir()
	s := newServer(dir, testCode)
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	return &phone{t: t, url: ts.URL, code: testCode}, s, dir
}

func listDir(t *testing.T, dir string) string {
	es, err := os.ReadDir(dir)
	if err != nil {
		t.Fatal(err)
	}
	var n []string
	for _, e := range es {
		if e.Name() != tmpName {
			n = append(n, e.Name())
		}
	}
	return strings.Join(n, " ")
}

func TestLosslessAndNoOverwrite(t *testing.T) {
	p, _, dir := setup(t)
	heic, mov := make([]byte, 3<<20+7), make([]byte, 5<<20+1)
	rand.Read(heic)
	rand.Read(mov)
	files := map[string][]byte{"IMG_1.HEIC": heic, "IMG_1.MOV": mov}
	if st, v := p.send("IMG_1", files, "IMG_1.HEIC", "IMG_1.MOV"); st != 200 || v["duplicate"] != false {
		t.Fatal(st, v)
	}
	for n, want := range files {
		if got, _ := os.ReadFile(filepath.Join(dir, n)); !bytes.Equal(got, want) {
			t.Fatal(n, "內容不同")
		}
		if st, _ := os.Stat(filepath.Join(dir, n)); !st.ModTime().Equal(time.UnixMilli(1700000000123)) {
			t.Fatal("時間", st.ModTime())
		}
	}
	// 重送同一張：不產生第二份
	if st, v := p.send("IMG_1", files, "IMG_1.HEIC", "IMG_1.MOV"); st != 200 || v["duplicate"] != true {
		t.Fatal(st, v)
	}
	// 只有 MOV 不同：整組換編號，原檔不動
	files2 := map[string][]byte{"IMG_1.HEIC": heic, "IMG_1.MOV": []byte("other")}
	if st, _ := p.send("IMG_1", files2, "IMG_1.HEIC", "IMG_1.MOV"); st != 200 {
		t.Fatal(st)
	}
	if got := listDir(t, dir); got != "IMG_1.HEIC IMG_1.MOV IMG_1_2.HEIC IMG_1_2.MOV" {
		t.Fatal(got)
	}
	if got, _ := os.ReadFile(filepath.Join(dir, "IMG_1.MOV")); !bytes.Equal(got, mov) {
		t.Fatal("原檔被改動")
	}
	if fs, _ := filepath.Glob(filepath.Join(dir, tmpName, "*")); len(fs) != 0 {
		t.Fatal("暫存檔殘留", fs)
	}
}

func TestRejects(t *testing.T) {
	p, s, dir := setup(t)
	bad := &phone{t: t, url: p.url, code: "WRONG234"}
	if st, _ := bad.do("GET", "/check", nil, shaHex(nil)); st != 401 {
		t.Fatal(st)
	}
	if st, _ := bad.do("PUT", "/upload?s=session-x&i=0", []byte("x"), shaHex([]byte("x"))); st != 401 {
		t.Fatal(st)
	}
	if st, _ := p.do("PUT", "/upload?s=session-x&i=0", []byte("damaged"), shaHex([]byte("original"))); st != 422 {
		t.Fatal("損壞的檔案應被拒絕", st)
	}
	if st, _ := p.do("PUT", "/upload?s=../../etc&i=0", []byte("x"), shaHex([]byte("x"))); st != 400 {
		t.Fatal(st)
	}
	// 少傳一個檔就要求存檔
	b := []byte("x")
	p.do("PUT", "/upload?s=session-y&i=0", b, shaHex(b))
	f := map[string]any{"name": "a.jpg", "sha256": shaHex(b), "size": 1}
	body, _ := json.Marshal(map[string]any{"session": "session-y", "files": []any{f, f}})
	if st, _ := p.do("POST", "/commit", body, shaHex(body)); st != 409 {
		t.Fatal(st)
	}
	if got := listDir(t, dir); got != "" {
		t.Fatal(got)
	}
	s.dir = filepath.Join(dir, "gone")
	if st, _ := p.do("GET", "/check", nil, shaHex(nil)); st != 503 {
		t.Fatal(st)
	}
	if st, _ := p.do("PUT", "/upload?s=session-z&i=0", b, shaHex(b)); st != 503 {
		t.Fatal(st)
	}
	if _, err := os.Stat(s.dir); err == nil {
		t.Fatal("不應自行建立消失的資料夾")
	}
}

func TestBrokenUploadLeavesNothing(t *testing.T) {
	p, _, dir := setup(t)
	pr, pw := io.Pipe()
	uri, sha := "/upload?s=session-q&i=0", shaHex([]byte("whatever"))
	req, _ := http.NewRequest("PUT", p.url+uri, pr)
	req.ContentLength = 1 << 20
	req.Header.Set("X-Nonce", "nonce-aaaaaaaaaaaaaaa")
	req.Header.Set("X-SHA256", sha)
	req.Header.Set("X-Auth", sign(testCode, "req", "PUT", uri, "nonce-aaaaaaaaaaaaaaa", sha))
	go func() { pw.Write(make([]byte, 5000)); pw.CloseWithError(io.ErrUnexpectedEOF) }()
	if res, err := http.DefaultClient.Do(req); err == nil && res.StatusCode == 200 {
		t.Fatal("斷線卻成功")
	}
	for i := 0; i < 50; i++ {
		if fs, _ := filepath.Glob(filepath.Join(dir, tmpName, "*")); len(fs) == 0 {
			return
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatal("暫存檔殘留")
}

func TestUploadWithoutLength(t *testing.T) {
	p, _, _ := setup(t)
	b := []byte("chunked body")
	for sha, want := range map[string]int{shaHex(b): 200, shaHex([]byte("other")): 422} {
		uri, nonce := "/upload?s=session-c&i=0", "nonce-bbbbbbbbbbbbbbb"
		req, _ := http.NewRequest("PUT", p.url+uri, io.MultiReader(bytes.NewReader(b)))
		req.ContentLength = -1
		req.Header.Set("X-Nonce", nonce)
		req.Header.Set("X-SHA256", sha)
		req.Header.Set("X-Auth", sign(testCode, "req", "PUT", uri, nonce, sha))
		res, err := http.DefaultClient.Do(req)
		if err != nil || res.StatusCode != want {
			t.Fatal(err, res)
		}
		res.Body.Close()
	}
}

func TestNames(t *testing.T) {
	for in, want := range map[string]string{
		"../../a.jpg": "_.._.._a.jpg", "CON.jpg": "_CON.jpg", "照片 1.HEIC": "照片 1.HEIC",
		"a:b?.mov": "a_b_.mov", "x. ": "x", "": "_", "..": "_", ".bashrc": "_.bashrc", "com1": "_com1",
	} {
		if got := sanitize(in); got != want {
			t.Errorf("%q -> %q 應為 %q", in, got, want)
		}
	}
	if got := sanitize(strings.Repeat("照", 200) + ".heic"); len(got) > 200 || !strings.HasSuffix(got, "照.heic") {
		t.Error(got)
	}
	if got := groupNames("A", []string{"A.jpg", "a.JPG", "A_edited.jpg"}, 2); fmt.Sprint(got) != "[A_2.jpg a_2-1.JPG A_2_edited.jpg]" {
		t.Error(got)
	}
}
