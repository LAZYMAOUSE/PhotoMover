package main

import (
	"os/exec"
	"runtime"
	"strings"
	"syscall"
	"unsafe"
)

var kernel32 = syscall.NewLazyDLL("kernel32.dll")

func freeSpace(dir string) (int64, error) {
	p, err := syscall.UTF16PtrFromString(dir)
	if err != nil {
		return 0, err
	}
	var free uint64
	ok, _, e := kernel32.NewProc("GetDiskFreeSpaceExW").Call(uintptr(unsafe.Pointer(p)), uintptr(unsafe.Pointer(&free)), 0, 0)
	if ok == 0 {
		return 0, e
	}
	return int64(free), nil
}

func syncDir(string) error { return nil } // Windows 不支援對資料夾 fsync

func hideDir(dir string) {
	if p, err := syscall.UTF16PtrFromString(dir); err == nil {
		syscall.SetFileAttributes(p, syscall.FILE_ATTRIBUTE_HIDDEN)
	}
}

// keepAwake 在程式執行期間避免電腦自動睡眠（螢幕仍可關閉）。
func keepAwake() {
	const continuous, systemRequired = 0x80000000, 0x00000001
	go func() {
		runtime.LockOSThread() // 這個狀態綁在執行緒上，執行緒結束就失效
		kernel32.NewProc("SetThreadExecutionState").Call(continuous | systemRequired)
		select {}
	}()
}

func pickFolder() (string, error) {
	script := `[Console]::OutputEncoding=[Text.Encoding]::UTF8
Add-Type -AssemblyName System.Windows.Forms
$o=New-Object System.Windows.Forms.Form -Property @{TopMost=$true}
$d=New-Object System.Windows.Forms.FolderBrowserDialog
$d.Description='選擇存放手機照片的資料夾'
if($d.ShowDialog($o) -eq 'OK'){[Console]::Out.Write($d.SelectedPath)}`
	out, err := exec.Command("powershell.exe", "-NoProfile", "-STA", "-Command", script).Output()
	return strings.TrimSpace(strings.TrimPrefix(string(out), "\ufeff")), err
}
