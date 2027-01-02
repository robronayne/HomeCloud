// Package notify silences alerts in Alertmanager, and sends messages through ntfy.
package notify

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"slices"
	"strings"
	"time"
)

const Creator = "homecloud-operator"

var client = &http.Client{Timeout: 15 * time.Second}

func request(ctx context.Context, method, address, token string, body, result any) error {
	var reader io.Reader
	if body != nil {
		data, err := json.Marshal(body)
		if err != nil {
			return err
		}
		reader = bytes.NewReader(data)
	}
	req, err := http.NewRequestWithContext(ctx, method, address, reader)
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/json")
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	response, err := client.Do(req)
	if err != nil {
		return err
	}
	defer response.Body.Close()
	data, err := io.ReadAll(io.LimitReader(response.Body, 8<<20))
	if err != nil {
		return err
	}
	if response.StatusCode >= 300 {
		return fmt.Errorf("%s answered %s: %.200s", req.URL.Host, response.Status, data)
	}
	if result == nil {
		return nil
	}
	return json.Unmarshal(data, result)
}

// Send puts news on your phone that is not an alert. The blue circle and the low priority say so, see
// "How They Are Written" in cluster/helm/ntfy/README.md.
func Send(ctx context.Context, server, topic, token, title, message string) error {
	return request(ctx, http.MethodPost, server, token, map[string]any{
		"topic": topic, "title": "🔵 " + title, "message": message, "priority": 2,
	}, nil)
}

type Matcher struct {
	Name    string `json:"name"`
	Value   string `json:"value"`
	IsRegex bool   `json:"isRegex"`
	IsEqual bool   `json:"isEqual"`
}

type Silence struct {
	ID        string    `json:"id,omitempty"`
	Matchers  []Matcher `json:"matchers"`
	StartsAt  time.Time `json:"startsAt"`
	EndsAt    time.Time `json:"endsAt"`
	CreatedBy string    `json:"createdBy"`
	Comment   string    `json:"comment"`
	Status    *struct {
		State string `json:"state"`
	} `json:"status,omitempty"`
}

func (s Silence) same(other Silence) bool {
	order := func(list []Matcher) []Matcher {
		list = slices.Clone(list)
		slices.SortFunc(list, func(a, b Matcher) int { return strings.Compare(a.Name, b.Name) })
		return list
	}
	difference := s.EndsAt.Sub(other.EndsAt).Abs()
	return difference < 2*time.Second && slices.Equal(order(s.Matchers), order(other.Matchers))
}

// Silences makes the active silences with this comment exactly the wanted ones, and returns
// their IDs. Alertmanager forgets them when it restarts, so this is repeated.
func Silences(ctx context.Context, server, comment string, wanted []Silence) ([]string, error) {
	var all []Silence
	if err := request(ctx, http.MethodGet, server+"/api/v2/silences", "", nil, &all); err != nil {
		return nil, err
	}
	var current []Silence
	for _, silence := range all {
		if silence.CreatedBy == Creator && silence.Comment == comment && silence.Status != nil && silence.Status.State != "expired" {
			current = append(current, silence)
		}
	}
	ids := []string{}
	// Adds before it removes, so nothing slips through in between
	for _, silence := range wanted {
		if i := slices.IndexFunc(current, silence.same); i >= 0 {
			ids = append(ids, current[i].ID)
			current = slices.Delete(current, i, i+1)
			continue
		}
		silence.CreatedBy, silence.Comment = Creator, comment
		var saved struct {
			SilenceID string `json:"silenceID"`
		}
		if err := request(ctx, http.MethodPost, server+"/api/v2/silences", "", silence, &saved); err != nil {
			return ids, err
		}
		ids = append(ids, saved.SilenceID)
	}
	for _, silence := range current {
		if err := request(ctx, http.MethodDelete, server+"/api/v2/silence/"+url.PathEscape(silence.ID), "", nil, nil); err != nil {
			return ids, err
		}
	}
	return ids, nil
}
