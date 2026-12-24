// photo-mover 電腦端：接收 iPhone 傳來的原始照片與影片，存到指定資料夾。
package main

import (
	"bufio"
	"crypto/rand"
	"encoding/json"
	"flag"
	"fmt"
	"math/big"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"time"
)

const defaultPort = 48620

type config struct {
	Dir  string `json:"dir"`
	Code string `json:"code"`
}

func configPath() string {
	base, err := os.UserConfigDir()
	if err != nil {
		base = "."
	}
	return filepath.Join(base, "photo-mover", "config.json")
}

func loadConfig() (c config) {
	if b, err := os.ReadFile(configPath()); err == nil {
		json.Unmarshal(b, &c)
	}
	return c
}

func saveConfig(c config) {
	b, _ := json.MarshalIndent(c, "", "  ")
	os.MkdirAll(filepath.Dir(configPath()), 0o700)
	if err := os.WriteFile(configPath(), b, 0o600); err != nil {
		fmt.Println("設定無法儲存：", err)
	}
}

func newCode() string {
	const chars = "23456789ABCDEFGHJKMNPQRSTUVWXYZ" // 去掉容易看錯的 0 O 1 I L
	var b strings.Builder
	for i := 0; i < 8; i++ {
		n, err := rand.Int(rand.Reader, big.NewInt(int64(len(chars))))
		if err != nil {
			panic(err)
		}
		b.WriteByte(chars[n.Int64()])
	}
	return b.String()
}

func localIPs() (out []string) {
	ifs, _ := net.Interfaces()
	for _, i := range ifs {
		if i.Flags&net.FlagUp == 0 || i.Flags&net.FlagLoopback != 0 {
			continue
		}
		addrs, _ := i.Addrs()
		for _, a := range addrs {
			if n, ok := a.(*net.IPNet); ok && n.IP.To4() != nil && !n.IP.IsLinkLocalUnicast() {
				out = append(out, fmt.Sprintf("%s  (%s)", n.IP, i.Name))
			}
		}
	}
	return out
}

func checkDir(dir string) (string, error) {
	dir, err := filepath.Abs(strings.Trim(strings.TrimSpace(dir), `"'`))
	if err != nil {
		return "", err
	}
	if !dirOK(dir) {
		return "", fmt.Errorf("找不到資料夾：%s", dir)
	}
	f, err := os.CreateTemp(dir, ".photo-mover-test-*")
	if err != nil {
		return "", fmt.Errorf("這個資料夾無法寫入：%w", err)
	}
	f.Close()
	os.Remove(f.Name())
	return dir, nil
}

// askDir 先開原生的選資料夾視窗，開不了就讓使用者輸入路徑。取消時回傳空字串。
func askDir(in *bufio.Scanner) string {
	fmt.Println("請在跳出的視窗選擇存放照片的資料夾……")
	dir, err := pickFolder()
	for {
		if dir != "" {
			d, e := checkDir(dir)
			if e == nil {
				return d
			}
			fmt.Println(e)
		} else if err == nil {
			return ""
		}
		err = nil
		fmt.Print("請輸入資料夾完整路徑（直接按 Enter 取消）：")
		if !in.Scan() {
			return ""
		}
		dir = strings.TrimSpace(in.Text())
	}
}

func quit(in *bufio.Scanner, a ...any) {
	fmt.Println(a...)
	if runtime.GOOS == "windows" {
		fmt.Print("按 Enter 關閉。")
		in.Scan()
	}
	os.Exit(1)
}

func main() {
	dirFlag := flag.String("dir", "", "存放照片的資料夾（不指定就用上次的，或跳出視窗選擇）")
	port := flag.Int("port", defaultPort, "連接埠")
	flag.Parse()
	in := bufio.NewScanner(os.Stdin)

	ln, err := net.Listen("tcp4", fmt.Sprintf(":%d", *port))
	if err != nil {
		quit(in, "無法啟動，可能已經開了另一個視窗：", err)
	}

	cfg := loadConfig()
	if *dirFlag != "" {
		if cfg.Dir, err = checkDir(*dirFlag); err != nil {
			quit(in, err)
		}
	} else if cfg.Dir == "" || !dirOK(cfg.Dir) {
		if cfg.Dir != "" {
			fmt.Println("找不到上次的資料夾：", cfg.Dir)
		}
		if cfg.Dir = askDir(in); cfg.Dir == "" {
			quit(in, "沒有選擇資料夾。")
		}
	}
	if len(cfg.Code) != 8 {
		cfg.Code = newCode()
	}
	saveConfig(cfg)
	cleanTmp(cfg.Dir)
	keepAwake()

	s := newServer(cfg.Dir, cfg.Code)
	s.log = func(f string, a ...any) { fmt.Printf(time.Now().Format("15:04:05 ")+f+"\n", a...) }
	go func() {
		for range time.Tick(10 * time.Minute) {
			s.expire(time.Hour)
		}
	}()
	go func() {
		h := &http.Server{Handler: s.handler(), ReadHeaderTimeout: 15 * time.Second, IdleTimeout: 5 * time.Minute}
		quit(in, "伺服器停止：", h.Serve(ln))
	}()

	show := func() {
		fmt.Println("\n────────────────────────────────")
		fmt.Println("  存到：  ", cfg.Dir)
		fmt.Println("  配對碼：", cfg.Code[:4]+" "+cfg.Code[4:])
		for _, ip := range localIPs() {
			fmt.Println("  位址：  ", ip)
		}
		if *port != defaultPort {
			fmt.Println("  連接埠：", *port)
		}
		fmt.Println("────────────────────────────────")
		fmt.Println("手機和電腦要在同一個 Wi-Fi。傳送時請不要關閉這個視窗。")
		fmt.Println("輸入 c 換資料夾、n 換配對碼、q 結束，再按 Enter。")
		fmt.Println()
	}
	show()
	for in.Scan() {
		switch strings.ToLower(strings.TrimSpace(in.Text())) {
		case "c":
			if d := askDir(in); d != "" {
				cfg.Dir = d
			}
		case "n":
			cfg.Code = newCode()
		case "q":
			cleanTmp(cfg.Dir)
			return
		default:
			continue
		}
		s.mu.Lock()
		s.dir, s.code = cfg.Dir, cfg.Code
		s.mu.Unlock()
		saveConfig(cfg)
		show()
	}
	select {} // 沒有鍵盤輸入（背景執行）時繼續服務
}
