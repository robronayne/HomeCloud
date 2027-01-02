package kuma

import (
	"context"
	"encoding/json"
	"fmt"
	"maps"
	"net/http"
	"net/http/httptest"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/coder/websocket"
)

var question = regexp.MustCompile(`^42(\d+)(\[.*\])$`)

// server behaves like Uptime Kuma: it ignores what arrives before its greeting.
type server struct {
	monitors map[string]Monitor
	next     int
	calls    []string
	// The alert that was saved last
	notification map[string]any
}

func (f *server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	conn, err := websocket.Accept(w, r, nil)
	if err != nil {
		return
	}
	ctx := r.Context()
	send := func(text string) { _ = conn.Write(ctx, websocket.MessageText, []byte(text)) }
	received := make(chan string, 10)
	go func() {
		defer close(received)
		for {
			_, data, err := conn.Read(ctx)
			if err != nil {
				return
			}
			received <- string(data)
		}
	}()
	send(`0{"sid":"a"}`)
	<-received
	send(`40{"sid":"b"}`)
	time.Sleep(50 * time.Millisecond)
	for len(received) > 0 {
		<-received
	}
	send(`42["info",{}]`)
	send("2")
	for packet := range received {
		match := question.FindStringSubmatch(packet)
		if match == nil {
			continue
		}
		var args []json.RawMessage
		var event string
		_ = json.Unmarshal([]byte(match[2]), &args)
		_ = json.Unmarshal(args[0], &event)
		f.calls = append(f.calls, event)
		answer := `{"ok":true}`
		switch event {
		case "needSetup":
			answer = "false"
		case "login":
			list, _ := json.Marshal(f.monitors)
			send(fmt.Sprintf(`42["monitorList",%s]`, list))
		case "getSettings":
			answer = `{"ok":true,"data":{"checkUpdate":false}}`
		case "add", "editMonitor":
			var monitor Monitor
			_ = json.Unmarshal(args[1], &monitor)
			if event == "add" {
				f.next++
				monitor["id"] = f.next
			}
			id := fmt.Sprint(monitor["id"])
			f.monitors[id] = monitor
			answer = `{"ok":true,"monitorID":` + id + `}`
		case "addNotification":
			_ = json.Unmarshal(args[1], &f.notification)
			answer = `{"ok":true,"id":7}`
		case "pauseMonitor", "resumeMonitor":
			f.monitors[string(args[1])]["active"] = event == "resumeMonitor"
		case "deleteMonitor":
			delete(f.monitors, string(args[1]))
		}
		send("43" + match[1] + "[" + answer + "]")
	}
}

func TestSync(t *testing.T) {
	kuma := &server{next: 100, monitors: map[string]Monitor{
		"1": {"id": 1, "name": "Services", "type": "group", "description": oldMark},
		"2": {"id": 2, "name": "Grafana", "type": "http", "description": oldMark, "url": "https://old"},
		"3": {"id": 3, "name": "Not deployed yet", "type": "http", "description": oldMark},
		"4": {"id": 4, "name": "Gone", "type": "http", "description": mark},
		"5": {"id": 5, "name": "Made by hand", "type": "http", "description": ""},
	}}
	web := httptest.NewServer(kuma)
	defer web.Close()
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	options := Options{URL: web.URL, Defaults: Monitor{"interval": 60}, Settings: map[string]any{"checkUpdate": false}}
	checks := []Check{
		{Name: "Grafana", Group: "Services", Monitor: Monitor{"type": "http", "url": "https://grafana"}},
		{Name: "Loki", Group: "Services", Monitor: Monitor{"type": "http", "url": "https://loki"}},
	}
	if err := Sync(ctx, options, checks, func(string) {}); err != nil {
		t.Fatal(err)
	}
	if got := strings.Join(slices.Sorted(maps.Keys(kuma.monitors)), " "); got != "1 101 2 3 5" {
		t.Errorf("the monitors are %s", got)
	}
	if m := kuma.monitors["2"]; m["url"] != "https://grafana" || m["description"] != mark || fmt.Sprint(m["parent"]) != "1" {
		t.Errorf("the old monitor was not taken over: %v", m)
	}

	kuma.calls = nil
	if err := Sync(ctx, options, checks, func(message string) { t.Errorf("changed again: %s", message) }); err != nil {
		t.Fatal(err)
	}
	for _, call := range kuma.calls {
		if call == "add" || call == "editMonitor" {
			t.Error("a second run without changes still saved something: " + strconv.Quote(call))
		}
	}
}

func TestPause(t *testing.T) {
	kuma := &server{next: 100, monitors: map[string]Monitor{
		"1": {"id": 1, "name": "Services", "type": "group", "description": mark, "active": true},
		"2": {"id": 2, "name": "Prometheus", "type": "http", "description": mark, "active": true},
		"3": {"id": 3, "name": "Paused by hand", "type": "http", "description": mark, "active": false},
	}}
	web := httptest.NewServer(kuma)
	defer web.Close()
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	options := Options{URL: web.URL, Settings: map[string]any{"checkUpdate": false}}
	// The second time, there must be nothing left to do
	for _, step := range []struct{ paused, changes bool }{{true, true}, {true, false}, {false, true}, {false, false}} {
		var messages []string
		checks := []Check{
			{Name: "Prometheus", Group: "Services", Paused: step.paused, Monitor: Monitor{"type": "http"}},
			{Name: "Paused by hand", Group: "Services", Paused: step.paused, Monitor: Monitor{"type": "http"}},
		}
		if err := Sync(ctx, options, checks, func(message string) { messages = append(messages, message) }); err != nil {
			t.Fatal(err)
		}
		if active := kuma.monitors["2"]["active"]; active == step.paused {
			t.Errorf("paused should be %t, and active is %v", step.paused, active)
		}
		if kuma.monitors["3"]["active"] != false {
			t.Error("it resumed what was paused by hand")
		}
		changed := slices.ContainsFunc(messages, func(m string) bool { return m == "Paused Prometheus" || m == "Resumed Prometheus" })
		if changed != step.changes || !step.changes && len(messages) > 0 {
			t.Errorf("paused %t: it did %q", step.paused, messages)
		}
	}
	if kuma.monitors["2"]["description"] != mark {
		t.Errorf("it is still marked: %v", kuma.monitors["2"])
	}
}

// Only what has "alert: true" gets the alert, which goes through the template of ntfy
func TestAlert(t *testing.T) {
	kuma := &server{next: 100, monitors: map[string]Monitor{}}
	web := httptest.NewServer(kuma)
	defer web.Close()
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	options := Options{URL: web.URL, Settings: map[string]any{"checkUpdate": false}, NtfyURL: "http://ntfy", NtfyTopic: "homecloud", NtfyToken: "tk_a"}
	checks := []Check{
		{Name: "Prometheus", Group: "Services", Alert: true, Monitor: Monitor{"type": "http"}},
		{Name: "Grafana", Group: "Services", Monitor: Monitor{"type": "http"}},
	}
	if err := Sync(ctx, options, checks, func(string) {}); err != nil {
		t.Fatal(err)
	}
	for key, want := range map[string]string{
		"type": "webhook", "webhookURL": "http://ntfy/homecloud?template=uptime-kuma", "webhookAdditionalHeaders": `{"Authorization":"Bearer tk_a"}`,
	} {
		if got := kuma.notification[key]; got != want {
			t.Errorf("%s is %v", key, got)
		}
	}
	for _, monitor := range kuma.monitors {
		list, _ := monitor["notificationIDList"].(map[string]any)
		if alerts := len(list) > 0; alerts != (monitor["name"] == "Prometheus") {
			t.Errorf("%v has the alerts %v", monitor["name"], list)
		}
	}
}
