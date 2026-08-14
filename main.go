package main

import (
	"flag"
	"log"
	"os"
	"path/filepath"
	"sort"
)

var exePath string

const (
	listenAddr  = "127.0.0.1:43900"
	scriptAddr  = "127.0.0.1:43901"
	playAddr    = "127.0.0.1:43902"
	luauAddr    = "127.0.0.1:43903"
	consoleAddr = "127.0.0.1:43904"
)

var exeFlag = flag.String("exe", "", "path to StudioMCP.exe; auto-detected if empty")

func resolveExe() string {
	if *exeFlag != "" {
		return *exeFlag
	}
	if env := os.Getenv("STUDIO_MCP_EXE"); env != "" {
		return env
	}
	versions := filepath.Join(os.Getenv("LOCALAPPDATA"), "Roblox", "Versions")
	matches, err := filepath.Glob(filepath.Join(versions, "version-*", "StudioMCP.exe"))
	if err != nil || len(matches) == 0 {
		log.Fatalf("StudioMCP.exe not found in %s; set -exe or env STUDIO_MCP_EXE", versions)
	}
	sort.Slice(matches, func(i, j int) bool {
		fi, ei := os.Stat(matches[i])
		fj, ej := os.Stat(matches[j])
		if ei != nil || ej != nil {
			return matches[i] > matches[j]
		}
		return fi.ModTime().After(fj.ModTime())
	})
	return matches[0]
}

func main() {
	log.SetFlags(log.Ltime)
	flag.Parse()
	exePath = resolveExe()
	log.Println("[daemon] StudioMCP.exe:", exePath)
	d := newDaemon()
	go d.manager()
	go d.keepalive()
	go d.scriptService()
	go d.playService()
	go d.luauService()
	go d.consoleService()
	d.httpServer()
}
