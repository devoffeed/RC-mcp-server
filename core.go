package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"os"
	"os/exec"
	"strings"
	"sync"
	"time"
)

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
