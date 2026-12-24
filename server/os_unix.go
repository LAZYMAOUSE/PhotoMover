//go:build !windows

package main

import (
	"os"
	"os/exec"
	"runtime"
	"strconv"
	"strings"
	"syscall"
)

func freeSpace(dir string) (int64, error) {
	var st syscall.Statfs_t
	if err := syscall.Statfs(dir, &st); err != nil {
		return 0, err
	}
	return int64(st.Bavail) * int64(st.Bsize), nil
}

func syncDir(dir string) error {
	d, err := os.Open(dir)
	if err != nil {
		return err
	}
	defer d.Close()
	d.Sync() // 部分外接碟格式不支援，內容本身已經 fsync 過
	return nil
}

func hideDir(string) {}

func keepAwake() {
	if runtime.GOOS == "darwin" {
		exec.Command("caffeinate", "-i", "-w", strconv.Itoa(os.Getpid())).Start()
	}
}

func pickFolder() (string, error) {
	cmd := exec.Command("zenity", "--file-selection", "--directory", "--title=選擇存放手機照片的資料夾")
	if runtime.GOOS == "darwin" {
		cmd = exec.Command("osascript", "-e", `POSIX path of (choose folder with prompt "選擇存放手機照片的資料夾")`)
	}
	out, err := cmd.Output()
	return strings.TrimSpace(string(out)), err
}
