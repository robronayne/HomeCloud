// Package kuma keeps the checks in Uptime Kuma the same as a list. Uptime Kuma has no config
// file and no API for this, so it talks to it the way its web page does, over Socket.IO.
package kuma

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strconv"
	"strings"
	"time"

	"github.com/coder/websocket"
)

// client speaks as much of Socket.IO 5 as this needs: events, and calls that get an answer.
type client struct {
	conn *websocket.Conn
	next int
	// Called for each event the server sends by itself
	onEvent func(name string, args []json.RawMessage)
}

func dial(ctx context.Context, url string, onEvent func(string, []json.RawMessage)) (*client, error) {
	url = "ws" + strings.TrimPrefix(strings.TrimSuffix(url, "/"), "http")
	conn, _, err := websocket.Dial(ctx, url+"/socket.io/?EIO=4&transport=websocket", nil)
	if err != nil {
		return nil, err
	}
	conn.SetReadLimit(32 << 20)
	c := &client{conn: conn, onEvent: onEvent}
	// "0" opens the connection, "40" joins the default namespace. The server answers both
	for _, step := range []struct{ expect, send string }{{"0", "40"}, {"40", ""}} {
		if err := c.readUntil(ctx, func(packet string) bool { return strings.HasPrefix(packet, step.expect) }); err != nil {
			c.close()
			return nil, err
		}
		if step.send != "" {
			if err := c.write(ctx, step.send); err != nil {
				c.close()
				return nil, err
			}
		}
	}
	return c, nil
}

func (c *client) close() { _ = c.conn.Close(websocket.StatusNormalClosure, "") }

func (c *client) write(ctx context.Context, packet string) error {
	return c.conn.Write(ctx, websocket.MessageText, []byte(packet))
}

// readUntil handles what the server sends until a packet is the one that is wanted.
func (c *client) readUntil(ctx context.Context, wanted func(packet string) bool) error {
	for {
		_, data, err := c.conn.Read(ctx)
		if err != nil {
			return err
		}
		packet := string(data)
		switch {
		case wanted(packet):
			return nil
		case packet == "2":
			if err := c.write(ctx, "3"); err != nil {
				return err
			}
		case strings.HasPrefix(packet, "42"):
			var event []json.RawMessage
			var name string
			if json.Unmarshal([]byte(packet[2:]), &event) == nil && len(event) > 0 && json.Unmarshal(event[0], &name) == nil {
				c.onEvent(name, event[1:])
			}
		case strings.HasPrefix(packet, "41"), strings.HasPrefix(packet, "44"), packet == "1":
			return errors.New("the server closed the connection")
		}
	}
}

// waitFor handles events until the condition is true.
func (c *client) waitFor(ctx context.Context, what string, condition func() bool) error {
	ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	for !condition() {
		if err := c.readUntil(ctx, func(packet string) bool { return strings.HasPrefix(packet, "42") && c.dispatched(packet) }); err != nil {
			return fmt.Errorf("%s never arrived: %w", what, err)
		}
	}
	return nil
}

func (c *client) dispatched(packet string) bool {
	var event []json.RawMessage
	var name string
	if json.Unmarshal([]byte(packet[2:]), &event) == nil && len(event) > 0 && json.Unmarshal(event[0], &name) == nil {
		c.onEvent(name, event[1:])
	}
	return true
}

// call sends an event and returns the first argument of the answer.
func (c *client) call(ctx context.Context, event string, args ...any) (json.RawMessage, error) {
	ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	body, err := json.Marshal(append([]any{event}, args...))
	if err != nil {
		return nil, err
	}
	id := strconv.Itoa(c.next)
	c.next++
	if err := c.write(ctx, "42"+id+string(body)); err != nil {
		return nil, fmt.Errorf("%s: %w", event, err)
	}
	var answer []json.RawMessage
	err = c.readUntil(ctx, func(packet string) bool {
		rest, found := strings.CutPrefix(packet, "43"+id+"[")
		return found && json.Unmarshal([]byte("["+rest), &answer) == nil
	})
	if err != nil {
		return nil, fmt.Errorf("%s: no answer: %w", event, err)
	}
	if len(answer) == 0 {
		return nil, nil
	}
	var result struct {
		OK  *bool  `json:"ok"`
		Msg string `json:"msg"`
	}
	if json.Unmarshal(answer[0], &result) == nil && result.OK != nil && !*result.OK {
		return nil, fmt.Errorf("%s: %s", event, result.Msg)
	}
	return answer[0], nil
}
