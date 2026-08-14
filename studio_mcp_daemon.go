package main

import (
	"bufio"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"sync"
	"time"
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

type rpcResult struct {
	Result json.RawMessage `json:"result,omitempty"`
	Error  string          `json:"error,omitempty"`
}

type daemon struct {
	mu          sync.Mutex
	id          int
	pending     map[string]chan *rpcResult
	writeMu     sync.Mutex
	curIn       io.WriteCloser
	curProc     *os.Process
	consoleMu   sync.Mutex
	consoleLast string
}

func newDaemon() *daemon {
	return &daemon{pending: map[string]chan *rpcResult{}}
}

func (d *daemon) nextID() string {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.id++
	return fmt.Sprintf("%d", d.id)
}

func (d *daemon) setProc(in io.WriteCloser, p *os.Process) {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.curIn = in
	d.curProc = p
}

func (d *daemon) register(id string, ch chan *rpcResult) {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.pending[id] = ch
}

func (d *daemon) resolve(id string, res *rpcResult) {
	d.mu.Lock()
	ch, ok := d.pending[id]
	if ok {
		delete(d.pending, id)
	}
	d.mu.Unlock()
	if ok {
		ch <- res
	}
}

func (d *daemon) failAll(err error) {
	d.mu.Lock()
	defer d.mu.Unlock()
	for id, ch := range d.pending {
		ch <- &rpcResult{Error: err.Error()}
		delete(d.pending, id)
	}
}

func (d *daemon) sendLine(line string) error {
	d.writeMu.Lock()
	defer d.writeMu.Unlock()
	d.mu.Lock()
	in := d.curIn
	d.mu.Unlock()
	if in == nil {
		return fmt.Errorf("proxy not running")
	}
	_, err := io.WriteString(in, line+"\n")
	return err
}

func (d *daemon) call(name string, args map[string]interface{}) (*rpcResult, error) {
	id := d.nextID()
	payload := map[string]interface{}{
		"jsonrpc": "2.0",
		"id":      id,
		"method":  "tools/call",
		"params": map[string]interface{}{
			"name":      name,
			"arguments": args,
		},
	}
	b, _ := json.Marshal(payload)
	ch := make(chan *rpcResult, 1)
	d.register(id, ch)
	if err := d.sendLine(string(b)); err != nil {
		d.mu.Lock()
		delete(d.pending, id)
		d.mu.Unlock()
		return nil, err
	}
	select {
	case res := <-ch:
		return res, nil
	case <-time.After(40 * time.Second):
		d.mu.Lock()
		delete(d.pending, id)
		d.mu.Unlock()
		return nil, fmt.Errorf("timeout waiting for %s", name)
	}
}

func extractText(res *rpcResult) string {
	if res.Error != "" {
		return "ERR: " + res.Error
	}
	var content struct {
		Content []struct {
			Type string `json:"type"`
			Text string `json:"text"`
		} `json:"content"`
		IsError bool `json:"isError"`
	}
	if err := json.Unmarshal(res.Result, &content); err != nil {
		return string(res.Result)
	}
	var sb strings.Builder
	for _, c := range content.Content {
		sb.WriteString(c.Text)
		sb.WriteString("\n")
	}
	if content.IsError {
		return "ERR: " + strings.TrimSpace(sb.String())
	}
	return strings.TrimSpace(sb.String())
}

func (d *daemon) manager() {
	for {
		cmd, stdout, err := d.spawn()
		if err != nil {
			log.Println("[manager] spawn failed:", err)
			time.Sleep(2 * time.Second)
			continue
		}
		scanner := bufio.NewScanner(stdout)
		scanner.Buffer(make([]byte, 1<<20), 1<<20)
		for scanner.Scan() {
			var msg struct {
				ID     string          `json:"id"`
				Result json.RawMessage `json:"result"`
				Error  *struct {
					Message string `json:"message"`
				} `json:"error"`
			}
			if json.Unmarshal(scanner.Bytes(), &msg) == nil && msg.ID != "" {
				var res rpcResult
				if msg.Error != nil {
					res.Error = msg.Error.Message
				} else {
					res.Result = msg.Result
				}
				d.resolve(msg.ID, &res)
			}
		}
		log.Println("[manager] proxy disconnected, restarting")
		d.failAll(fmt.Errorf("mcp proxy disconnected"))
		d.setProc(nil, nil)
		cmd.Process.Kill()
		time.Sleep(2 * time.Second)
	}
}

func (d *daemon) spawn() (*exec.Cmd, io.Reader, error) {
	cmd := exec.Command(exePath)
	cmd.Stderr = os.Stderr
	stdin, err := cmd.StdinPipe()
	if err != nil {
		return nil, nil, err
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return nil, nil, err
	}
	if err := cmd.Start(); err != nil {
		return nil, nil, err
	}
	d.setProc(stdin, cmd.Process)

	initPayload, _ := json.Marshal(map[string]interface{}{
		"jsonrpc": "2.0",
		"id":      d.nextID(),
		"method":  "initialize",
		"params": map[string]interface{}{
			"protocolVersion": "2024-11-05",
			"capabilities":    map[string]interface{}{},
			"clientInfo":      map[string]interface{}{"name": "studio-daemon", "version": "1.0"},
		},
	})
	if err := d.sendLine(string(initPayload)); err != nil {
		return nil, nil, err
	}
	return cmd, stdout, nil
}

func (d *daemon) keepalive() {
	for {
		time.Sleep(1200 * time.Millisecond)
		if d.proxyAlive() {
			d.ensureActiveStudio()
		}
	}
}

func (d *daemon) proxyAlive() bool {
	d.mu.Lock()
	defer d.mu.Unlock()
	return d.curProc != nil && d.curIn != nil
}

func (d *daemon) ensureActiveStudio() {
	res, err := d.call("list_roblox_studios", map[string]interface{}{})
	if err != nil || res == nil || res.Error != "" {
		return
	}
	var list struct {
		Studios []struct {
			ID     string `json:"id"`
			Name   string `json:"name"`
			Active bool   `json:"active"`
		} `json:"studios"`
	}
	if json.Unmarshal(res.Result, &list) != nil {
		return
	}
	for _, s := range list.Studios {
		if s.Active {
			return
		}
	}
	if len(list.Studios) > 0 {
		_, _ = d.call("set_active_studio", map[string]interface{}{"studio_id": list.Studios[0].ID})
	}
}

func (d *daemon) httpServer() {
	mux := http.NewServeMux()
	mux.HandleFunc("/health", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprintf(w, `{"ok":true,"proxy_alive":%v}`, d.proxyAlive())
	})
	mux.HandleFunc("/call", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		var req struct {
			Name string                 `json:"name"`
			Args map[string]interface{} `json:"args"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			http.Error(w, `{"error":"bad json"}`, 400)
			return
		}
		res, err := d.call(req.Name, req.Args)
		if err != nil {
			fmt.Fprintf(w, `{"error":%s}`, mustJSON(err.Error()))
			return
		}
		fmt.Fprintf(w, `{"result":%s,"error":%s}`, mustJSON(extractText(res)), mustJSON(res.Error))
	})
	d.registerHelp(mux)
	log.Println("[http] listening on", listenAddr)
	log.Fatal(http.ListenAndServe(listenAddr, mux))
}

func mustJSON(s string) string {
	b, _ := json.Marshal(s)
	return string(b)
}

const helpText = `======================== studio_mcp_daemon ========================
Мост между HTTP-запросами и Roblox Studio (через прокси StudioMCP.exe).
Все сервисы слушают 127.0.0.1. К POST-эндпоинтам нужно слать JSON-тело.

Быстрый старт (PowerShell):
  # Живы ли все 5 портов
  @(43900,43901,43902,43903,43904) | % { Invoke-RestMethod "http://127.0.0.1:$_/health" }

  # Запустить игру / вернуться в редактор
  Invoke-RestMethod http://127.0.0.1:43902/start -Method Post -Body '{}' -ContentType 'application/json'
  Invoke-RestMethod http://127.0.0.1:43902/stop  -Method Post -Body '{}' -ContentType 'application/json'

  # Выполнить Luau-код (например, на клиенте во время игры)
  $b = @{ code='print(game.Players.LocalPlayer.Name)'; datamodel_type='Client' } | ConvertTo-Json
  Invoke-RestMethod http://127.0.0.1:43903/execute -Method Post -Body $b -ContentType 'application/json'

  # Прочитать свежие строки консоли (только то, что появилось после прошлого запроса)
  Invoke-RestMethod http://127.0.0.1:43904/since -Method Post -Body '{}' -ContentType 'application/json'

  # Прочитать текст скрипта из игры
  Invoke-RestMethod http://127.0.0.1:43901/read -Method Post -Body '{"target_file":"game.StarterPack.Hammer.Client"}' -ContentType 'application/json'

ПОРТЫ
====================================================================
43900  rpc      — основные операции со студией (любые MCP-инструменты)
  POST /call {name, args}
    name — имя инструмента MCP, args — его аргументы.
    Доступные инструменты:
      execute_luau       {code}              — Luau-код (ТОЛЬКО в режиме Edit!)
      get_studio_state   {}                  — текущий режим студии
      get_console_output {}                  — весь лог студии (может быть большим)
      inspect_instance   {path}              — свойства объекта (напр. "Workspace.Model")
      insert_asset       {assetId, assetType, assetName?} — вставить ассет
      start_stop_play    {is_start: bool}    — то же, что и порт 43902
    Пример тела: {"name":"get_studio_state","args":{}}
    Ответ: {"result":"...","error":""}  (error заполняется при ошибке)

--------------------------------------------------------------------
43901  scripts  — чтение и правка скриптов прямо в игре
  POST /read {target_file}
    target_file — путь к скрипту точками, напр.
      "game.StarterPack.Hammer.Client"
    Ответ: {"content":"<текст скрипта>","error":""}
  POST /edit {target_file, className?, edits:[{old_string,new_string,replace_all}]}
    Замена фрагментов. old_string должен совпадать ТОЧНО (с пробелами).
    className (напр. "Script", "LocalScript", "ModuleScript") нужен
    ТОЛЬКО при создании нового скрипта; для нового скрипта первый edit
    должен иметь old_string = "" (задаёт начальное содержимое).
    Замечание: для крупных переписываний надёжнее полная перезапись
    через execute_luau на порту 43900, а потом проверка /read.

--------------------------------------------------------------------
43902  play     — управление режимом игра/редактор
  POST /start — запустить игру (Play)
  POST /stop  — остановить игру, вернуться в Edit
  POST /call  {is_start: true|false} — то же самое через одно тело

--------------------------------------------------------------------
43903  luau     — выполнение Luau-кода в ЛЮБОМ режиме
  POST /execute {code, datamodel_type}
    datamodel_type (по умолчанию "Client"):
      Edit   — в режиме редактора (то же, что execute_luau на 43900)
      Client — на клиенте (только в Play; есть game.Players.LocalPlayer)
      Server — на сервере (только в Play; есть Workspace)
    Пример тела:
      {"code":"print('привет', game.Players.LocalPlayer.Name)", "datamodel_type":"Client"}
    Полезно: читать состояние клиента (инвентарь, свойства), симулировать
    действия, ставить значения и т.п. Ошибки вернутся в "result" как "ERR: ...".

--------------------------------------------------------------------
43904  console  — работа с логом студии (окно Output)
  POST /tail  {lines?} — последние N строк лога (без N — весь лог)
  POST /since {lines?} — только НОВЫЕ строки с момента прошлого запроса
                         (первый вызов вернёт весь текущий лог)
  POST /grep  {pattern, lines?} — строки, подходящие под регулярное
                         выражение (например {"pattern":"HAMMER"})
  POST /reset — сбросить «курсор»: следующий /since вернёт только то,
                         что появится ПОСЛЕ этого момента
    Полезно: /since после /start и /execute — чтобы читать только
    свежие логи своих скриптов, не затапливаясь старыми.

====================================================================
GET / и GET /help на любом порту показывают эту справку.
`

func (d *daemon) registerHelp(mux *http.ServeMux) {
	handler := func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/" && r.URL.Path != "/help" {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Type", "text/plain; charset=utf-8")
		w.Write([]byte(helpText))
	}
	mux.HandleFunc("/", handler)
	mux.HandleFunc("/help", handler)
}

func (d *daemon) scriptService() {
	lineRe := regexp.MustCompile(`(?m)^[ \t]*\d+→`)

	stripLines := func(s string) string {
		return strings.TrimSpace(lineRe.ReplaceAllString(s, ""))
	}

	mux := http.NewServeMux()
	mux.HandleFunc("/health", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprintf(w, `{"ok":true}`)
	})
	mux.HandleFunc("/read", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		var req struct {
			TargetFile string `json:"target_file"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil || req.TargetFile == "" {
			fmt.Fprintf(w, `{"error":%s}`, mustJSON("target_file required"))
			return
		}
		res, err := d.call("script_read", map[string]interface{}{
			"target_file":             req.TargetFile,
			"should_read_entire_file": true,
		})
		if err != nil {
			fmt.Fprintf(w, `{"error":%s}`, mustJSON(err.Error()))
			return
		}
		if res.Error != "" {
			fmt.Fprintf(w, `{"error":%s}`, mustJSON(res.Error))
			return
		}
		raw := extractText(res)
		if strings.HasPrefix(raw, "ERR:") {
			fmt.Fprintf(w, `{"error":%s}`, mustJSON(strings.TrimPrefix(raw, "ERR: ")))
			return
		}
		fmt.Fprintf(w, `{"content":%s}`, mustJSON(stripLines(raw)))
	})
	mux.HandleFunc("/edit", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		var req struct {
			TargetFile string `json:"target_file"`
			ClassName  string `json:"className"`
			Edits      []struct {
				OldString  string `json:"old_string"`
				NewString  string `json:"new_string"`
				ReplaceAll bool   `json:"replace_all"`
			} `json:"edits"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil || req.TargetFile == "" {
			fmt.Fprintf(w, `{"error":%s}`, mustJSON("target_file and edits required"))
			return
		}
		edits := make([]map[string]interface{}, 0, len(req.Edits))
		for _, e := range req.Edits {
			edits = append(edits, map[string]interface{}{
				"old_string":  e.OldString,
				"new_string":  e.NewString,
				"replace_all": e.ReplaceAll,
			})
		}
		res, err := d.call("multi_edit", map[string]interface{}{
			"file_path":      req.TargetFile,
			"edits":          edits,
			"className":      req.ClassName,
			"datamodel_type": "Edit",
		})
		if err != nil {
			fmt.Fprintf(w, `{"error":%s}`, mustJSON(err.Error()))
			return
		}
		if res.Error != "" {
			fmt.Fprintf(w, `{"error":%s}`, mustJSON(res.Error))
			return
		}
		fmt.Fprintf(w, `{"result":%s,"error":""}`, mustJSON(extractText(res)))
	})
	d.registerHelp(mux)
	log.Println("[script] listening on", scriptAddr)
	log.Fatal(http.ListenAndServe(scriptAddr, mux))
}

func (d *daemon) playService() {
	respond := func(w http.ResponseWriter, res *rpcResult, err error) {
		w.Header().Set("Content-Type", "application/json")
		if err != nil {
			fmt.Fprintf(w, `{"error":%s}`, mustJSON(err.Error()))
			return
		}
		fmt.Fprintf(w, `{"result":%s,"error":%s}`, mustJSON(extractText(res)), mustJSON(res.Error))
	}
	mux := http.NewServeMux()
	mux.HandleFunc("/health", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprintf(w, `{"ok":true}`)
	})
	mux.HandleFunc("/call", func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			IsStart *bool `json:"is_start"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil || req.IsStart == nil {
			fmt.Fprintf(w, `{"error":%s}`, mustJSON("is_start (true/false) required"))
			return
		}
		res, err := d.call("start_stop_play", map[string]interface{}{"is_start": *req.IsStart})
		respond(w, res, err)
	})
	mux.HandleFunc("/start", func(w http.ResponseWriter, r *http.Request) {
		res, err := d.call("start_stop_play", map[string]interface{}{"is_start": true})
		respond(w, res, err)
	})
	mux.HandleFunc("/stop", func(w http.ResponseWriter, r *http.Request) {
		res, err := d.call("start_stop_play", map[string]interface{}{"is_start": false})
		respond(w, res, err)
	})
	d.registerHelp(mux)
	log.Println("[play] listening on", playAddr)
	log.Fatal(http.ListenAndServe(playAddr, mux))
}

func (d *daemon) luauService() {
	respond := func(w http.ResponseWriter, res *rpcResult, err error) {
		w.Header().Set("Content-Type", "application/json")
		if err != nil {
			fmt.Fprintf(w, `{"error":%s}`, mustJSON(err.Error()))
			return
		}
		fmt.Fprintf(w, `{"result":%s,"error":%s}`, mustJSON(extractText(res)), mustJSON(res.Error))
	}
	handleExecute := func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			Code          string `json:"code"`
			DatamodelType string `json:"datamodel_type"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil || strings.TrimSpace(req.Code) == "" {
			fmt.Fprintf(w, `{"error":%s}`, mustJSON("code required"))
			return
		}
		if req.DatamodelType == "" {
			req.DatamodelType = "Client"
		}
		switch req.DatamodelType {
		case "Edit", "Client", "Server":
		default:
			fmt.Fprintf(w, `{"error":%s}`, mustJSON("datamodel_type must be Edit, Client or Server"))
			return
		}
		res, err := d.call("execute_luau", map[string]interface{}{
			"code":           req.Code,
			"datamodel_type": req.DatamodelType,
		})
		respond(w, res, err)
	}
	mux := http.NewServeMux()
	mux.HandleFunc("/health", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprintf(w, `{"ok":true}`)
	})
	mux.HandleFunc("/execute", handleExecute)
	mux.HandleFunc("/call", handleExecute)
	d.registerHelp(mux)
	log.Println("[luau] listening on", luauAddr)
	log.Fatal(http.ListenAndServe(luauAddr, mux))
}

func (d *daemon) lastLines(s string, n int) string {
	if n <= 0 {
		return s
	}
	lines := strings.Split(strings.TrimRight(s, "\n"), "\n")
	if len(lines) > n {
		lines = lines[len(lines)-n:]
	}
	return strings.Join(lines, "\n")
}

func (d *daemon) consoleService() {
	fetch := func() (string, error) {
		res, err := d.call("get_console_output", map[string]interface{}{})
		if err != nil {
			return "", err
		}
		if res.Error != "" {
			return "", errors.New(res.Error)
		}
		return extractText(res), nil
	}
	respond := func(w http.ResponseWriter, obj map[string]interface{}) {
		w.Header().Set("Content-Type", "application/json")
		b, _ := json.Marshal(obj)
		w.Write(b)
	}
	mux := http.NewServeMux()
	mux.HandleFunc("/health", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprintf(w, `{"ok":true}`)
	})
	mux.HandleFunc("/tail", func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			Lines int `json:"lines"`
		}
		_ = json.NewDecoder(r.Body).Decode(&req)
		full, err := fetch()
		if err != nil {
			respond(w, map[string]interface{}{"error": err.Error()})
			return
		}
		d.consoleMu.Lock()
		d.consoleLast = full
		d.consoleMu.Unlock()
		respond(w, map[string]interface{}{"result": d.lastLines(full, req.Lines), "error": ""})
	})
	mux.HandleFunc("/grep", func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			Pattern string `json:"pattern"`
			Lines   int    `json:"lines"`
		}
		_ = json.NewDecoder(r.Body).Decode(&req)
		if req.Pattern == "" {
			respond(w, map[string]interface{}{"error": "pattern required"})
			return
		}
		full, err := fetch()
		if err != nil {
			respond(w, map[string]interface{}{"error": err.Error()})
			return
		}
		re, rerr := regexp.Compile(req.Pattern)
		if rerr != nil {
			respond(w, map[string]interface{}{"error": "bad regex: " + rerr.Error()})
			return
		}
		var matched []string
		for _, line := range strings.Split(full, "\n") {
			if re.MatchString(line) {
				matched = append(matched, line)
			}
		}
		if req.Lines > 0 && len(matched) > req.Lines {
			matched = matched[len(matched)-req.Lines:]
		}
		respond(w, map[string]interface{}{"result": strings.Join(matched, "\n"), "error": ""})
	})
	mux.HandleFunc("/since", func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			Lines int `json:"lines"`
		}
		_ = json.NewDecoder(r.Body).Decode(&req)
		full, err := fetch()
		if err != nil {
			respond(w, map[string]interface{}{"error": err.Error()})
			return
		}
		d.consoleMu.Lock()
		prev := d.consoleLast
		var newPart string
		if prev == "" {
			newPart = full
		} else if strings.HasSuffix(full, prev) && len(full) > len(prev) {
			newPart = full[:len(full)-len(prev)]
		} else if strings.HasPrefix(full, prev) {
			newPart = strings.TrimPrefix(full, prev)
		} else {
			newPart = full
		}
		d.consoleLast = full
		d.consoleMu.Unlock()
		if req.Lines > 0 {
			newPart = d.lastLines(newPart, req.Lines)
		}
		respond(w, map[string]interface{}{"result": newPart, "error": ""})
	})
	mux.HandleFunc("/reset", func(w http.ResponseWriter, r *http.Request) {
		full, err := fetch()
		if err != nil {
			respond(w, map[string]interface{}{"error": err.Error()})
			return
		}
		d.consoleMu.Lock()
		d.consoleLast = full
		d.consoleMu.Unlock()
		respond(w, map[string]interface{}{"result": "ok", "error": ""})
	})
	d.registerHelp(mux)
	log.Println("[console] listening on", consoleAddr)
	log.Fatal(http.ListenAndServe(consoleAddr, mux))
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
