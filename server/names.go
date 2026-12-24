package main

import (
	"path/filepath"
	"strconv"
	"strings"
	"unicode/utf8"
)

// sanitize 讓手機傳來的檔名在 Windows / macOS / Linux 都能安全存檔，且不可能跳出目標資料夾。
func sanitize(name string) string {
	name = strings.ToValidUTF8(name, "_")
	name = strings.Map(func(r rune) rune {
		if r < 0x20 || r == 0x7f || strings.ContainsRune(`/\:*?"<>|`, r) {
			return '_'
		}
		return r
	}, name)
	ext := filepath.Ext(name)
	base := strings.TrimSuffix(name, ext)
	if len(ext) > 20 {
		base, ext = name, ""
	}
	for len(base) > 180 {
		_, n := utf8.DecodeLastRuneInString(base)
		base = base[:len(base)-n]
	}
	name = strings.TrimRight(base+ext, ". ")
	if name == "" || strings.HasPrefix(name, ".") {
		name = "_" + name
	}
	first, _, _ := strings.Cut(strings.ToUpper(name), ".")
	switch first = strings.TrimSpace(first); {
	case first == "CON", first == "PRN", first == "AUX", first == "NUL",
		len(first) == 4 && (strings.HasPrefix(first, "COM") || strings.HasPrefix(first, "LPT")) && first[3] >= '0' && first[3] <= '9':
		name = "_" + name
	}
	return name
}

// groupNames 產生同一張照片所有檔案的第 k 組候選檔名。
// 整組共用同一個編號，Live Photo 的 HEIC 與 MOV 才不會被拆散。
func groupNames(stem string, names []string, k int) []string {
	out := make([]string, len(names))
	used := map[string]bool{}
	for i, n := range names {
		if k > 1 {
			suffix := "_" + strconv.Itoa(k)
			if stem != "" && strings.HasPrefix(n, stem) {
				n = stem + suffix + n[len(stem):]
			} else {
				ext := filepath.Ext(n)
				n = strings.TrimSuffix(n, ext) + suffix + ext
			}
		}
		n = sanitize(n)
		for j := 0; used[strings.ToLower(n)]; j++ {
			ext := filepath.Ext(n)
			n = strings.TrimSuffix(n, ext) + "-" + strconv.Itoa(i+j) + ext
		}
		used[strings.ToLower(n)] = true
		out[i] = n
	}
	return out
}
