package kuma

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"reflect"
	"slices"
)

const (
	// Marks what this may change or delete
	mark = "Managed by homecloud-operator"
	// What sync.js used before there was an operator. These are taken over once something wants
	// them, which keeps their history, and are never deleted before that.
	oldMark = "Managed by Helm"
	// Marks what this paused, and so may resume. Something that was paused by hand stays paused
	pausedMark = mark + ", which paused it during maintenance"
)

// Monitor has settings by the names Uptime Kuma uses.
type Monitor map[string]any

// Check is one monitor, under a heading.
type Check struct {
	Name  string
	Group string
	// Send Uptime Kuma's own alert when it is down
	Alert bool
	// Do not check it for now
	Paused  bool
	Monitor Monitor
}

type Options struct {
	URL, Username, Password string
	// For every monitor
	Defaults Monitor
	// The settings page
	Settings map[string]any
	// Where alerts go. Without a token there are none
	NtfyURL, NtfyTopic, NtfyToken string
}

// What Uptime Kuma expects from its own web page and fails without
func required() Monitor {
	return Monitor{
		"type": "http", "method": "GET", "timeout": 20, "resendInterval": 0, "maxredirects": 5,
		"accepted_statuscodes": []string{"200-299"}, "notificationIDList": map[string]bool{},
		"conditions": []any{}, "kafkaProducerBrokers": []any{},
		"kafkaProducerSaslOptions": map[string]string{"mechanism": "None"},
		"rabbitmqNodes":            []any{}, "parent": nil,
		"expiryNotification": false, "domainExpiryNotification": false,
	}
}

type session struct {
	*client
	ready         bool
	monitors      map[string]Monitor
	notifications []map[string]any
	// Tells what changed
	log func(message string)
}

// Sync makes the login, the settings and the monitors what they should be.
func Sync(ctx context.Context, options Options, checks []Check, log func(string)) error {
	s := &session{log: log}
	connection, err := dial(ctx, options.URL, s.event)
	if err != nil {
		return fmt.Errorf("Uptime Kuma does not answer: %w", err)
	}
	s.client = connection
	defer s.close()

	// It ignores every question that arrives before it has sent this
	if err := s.waitFor(ctx, "the greeting", func() bool { return s.ready }); err != nil {
		return err
	}
	if err := s.login(ctx, options); err != nil {
		return err
	}
	if err := s.waitFor(ctx, "the list of monitors", func() bool { return s.monitors != nil }); err != nil {
		return err
	}
	if err := s.saveSettings(ctx, options); err != nil {
		return err
	}
	alert, err := s.saveNotification(ctx, options)
	if err != nil {
		return err
	}
	return s.saveChecks(ctx, options, checks, alert)
}

func (s *session) event(name string, args []json.RawMessage) {
	if len(args) == 0 {
		return
	}
	switch name {
	case "info":
		s.ready = true
	case "monitorList":
		list := map[string]Monitor{}
		if json.Unmarshal(args[0], &list) == nil {
			s.monitors = list
		}
	case "notificationList":
		_ = json.Unmarshal(args[0], &s.notifications)
	}
}

func (s *session) login(ctx context.Context, options Options) error {
	answer, err := s.call(ctx, "needSetup")
	if err != nil {
		return err
	}
	if string(answer) == "true" {
		if _, err := s.call(ctx, "setup", options.Username, options.Password); err != nil {
			return err
		}
		s.log("Created the login")
	}
	_, err = s.call(ctx, "login", map[string]string{"username": options.Username, "password": options.Password, "token": ""})
	return err
}

func (s *session) saveSettings(ctx context.Context, options Options) error {
	answer, err := s.call(ctx, "getSettings")
	if err != nil {
		return err
	}
	var current struct {
		Data map[string]any `json:"data"`
	}
	if err := json.Unmarshal(answer, &current); err != nil {
		return err
	}
	if current.Data == nil {
		return errors.New("Uptime Kuma sent no settings")
	}
	if includes(current.Data, options.Settings) {
		return nil
	}
	maps.Copy(current.Data, options.Settings)
	if _, err := s.call(ctx, "setSettings", current.Data, options.Password); err != nil {
		return err
	}
	s.log("Updated the settings")
	return nil
}

// saveNotification returns the number of the alert for the few monitors nothing else watches.
func (s *session) saveNotification(ctx context.Context, options Options) (string, error) {
	if options.NtfyToken == "" {
		return "", nil
	}
	headers, err := json.Marshal(map[string]string{"Authorization": "Bearer " + options.NtfyToken})
	if err != nil {
		return "", err
	}
	// Its own kind "ntfy" always adds a button with a link. As a webhook, the template in
	// cluster/helm/ntfy/files/uptime-kuma.yml writes the message, like for every other alert
	wanted := map[string]any{
		"name": "ntfy (" + mark + ")", "type": "webhook", "isDefault": false, "applyExisting": false,
		"webhookURL":         options.NtfyURL + "/" + options.NtfyTopic + "?template=uptime-kuma",
		"httpMethod":         "post",
		"webhookContentType": "json", "webhookAdditionalHeaders": string(headers),
	}
	var id any
	for _, notification := range s.notifications {
		if notification["name"] == wanted["name"] || notification["name"] == "ntfy ("+oldMark+")" {
			id = notification["id"]
			var current map[string]any
			if text, ok := notification["config"].(string); ok && json.Unmarshal([]byte(text), &current) == nil && includes(current, wanted) {
				return fmt.Sprint(id), nil
			}
		}
	}
	answer, err := s.call(ctx, "addNotification", wanted, id)
	if err != nil {
		return "", err
	}
	var saved struct {
		ID json.Number `json:"id"`
	}
	if err := json.Unmarshal(answer, &saved); err != nil {
		return "", err
	}
	s.log("Updated the alert")
	return saved.ID.String(), nil
}

func (s *session) saveChecks(ctx context.Context, options Options, checks []Check, alert string) error {
	keep := map[string]bool{}
	groups := map[string]any{}
	var problems []error
	for _, check := range checks {
		if _, exists := groups[check.Group]; !exists {
			group, err := s.save(ctx, check.Group, options.Defaults, Monitor{"type": "group"})
			if err != nil {
				return err
			}
			groups[check.Group] = group["id"]
			keep[check.Group] = true
		}
		// Even if saving fails, or a mistake would delete its history
		keep[check.Name] = true
		wanted := Monitor{"parent": groups[check.Group], "notificationIDList": map[string]bool{}}
		if check.Alert && alert != "" {
			wanted["notificationIDList"] = map[string]bool{alert: true}
		}
		maps.Copy(wanted, check.Monitor)
		monitor, err := s.save(ctx, check.Name, options.Defaults, wanted)
		if err == nil {
			err = s.pause(ctx, monitor, check.Paused)
		}
		if err != nil {
			problems = append(problems, fmt.Errorf("%s: %w", check.Name, err))
		}
	}
	for _, id := range slices.Sorted(maps.Keys(s.monitors)) {
		old := s.monitors[id]
		name, _ := old["name"].(string)
		if old["description"] != mark && old["description"] != pausedMark || keep[name] {
			continue
		}
		if _, err := s.call(ctx, "deleteMonitor", old["id"], false); err != nil {
			problems = append(problems, err)
			continue
		}
		s.log("Removed " + name)
	}
	return errors.Join(problems...)
}

// pause stops or resumes one monitor. Uptime Kuma only sends an alert when something goes down, so
// without its alert but still checked, something that stays down would never be reported. After a
// pause it compares with the last result from before.
func (s *session) pause(ctx context.Context, monitor Monitor, paused bool) error {
	name, _ := monitor["name"].(string)
	ours := monitor["description"] == pausedMark
	// A new one has no "active" yet, and runs
	active, known := monitor["active"].(bool)
	describe := func(description string) error {
		changed := maps.Clone(monitor)
		// It runs both before a pause and after resuming
		changed["description"], changed["active"] = description, true
		_, err := s.call(ctx, "editMonitor", changed)
		return err
	}
	switch {
	case paused && (active || !known):
		// Marked first and unmarked last, so that it is never left paused without a mark
		if !ours {
			if err := describe(pausedMark); err != nil {
				return err
			}
		}
		if _, err := s.call(ctx, "pauseMonitor", monitor["id"]); err != nil {
			return err
		}
		s.log("Paused " + name)
	case !paused && ours:
		if _, err := s.call(ctx, "resumeMonitor", monitor["id"]); err != nil {
			return err
		}
		if err := describe(mark); err != nil {
			return err
		}
		s.log("Resumed " + name)
	}
	return nil
}

// save adds or changes one monitor, and returns it.
func (s *session) save(ctx context.Context, name string, defaults, settings Monitor) (Monitor, error) {
	wanted := Monitor{"type": "http"}
	maps.Copy(wanted, defaults)
	maps.Copy(wanted, settings)
	wanted["name"] = name
	wanted["description"] = mark

	for _, current := range s.monitors {
		if current["name"] != name || (current["description"] != mark && current["description"] != pausedMark && current["description"] != oldMark) {
			continue
		}
		if current["description"] == pausedMark {
			wanted["description"] = pausedMark
		}
		if includes(current, wanted) {
			return current, nil
		}
		changed := maps.Clone(current)
		maps.Copy(changed, wanted)
		if _, err := s.call(ctx, "editMonitor", changed); err != nil {
			return nil, err
		}
		s.log("Updated " + name)
		return changed, nil
	}

	added := required()
	maps.Copy(added, wanted)
	answer, err := s.call(ctx, "add", added)
	if err != nil {
		return nil, err
	}
	var reply struct {
		MonitorID any `json:"monitorID"`
	}
	if err := json.Unmarshal(answer, &reply); err != nil {
		return nil, err
	}
	s.log("Added " + name)
	added["id"] = reply.MonitorID
	return added, nil
}

// includes tells whether current already has every wanted setting.
func includes(current, wanted map[string]any) bool {
	for key, value := range wanted {
		if !reflect.DeepEqual(normal(current[key]), normal(value)) {
			return false
		}
	}
	return true
}

// normal gives numbers and lists the types they have after a trip through JSON.
func normal(value any) any {
	data, err := json.Marshal(value)
	if err != nil {
		return value
	}
	var result any
	if json.Unmarshal(data, &result) != nil {
		return value
	}
	return result
}
