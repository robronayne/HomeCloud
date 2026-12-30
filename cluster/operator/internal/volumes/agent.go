// Package volumes measures the claims on each Pi. Kubernetes reports no usage for local-path.
package volumes

import (
	"context"
	"encoding/json"
	"io/fs"
	"log/slog"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"
)

// Size is what one volume takes up.
type Size struct {
	Bytes      int64     `json:"bytes"`
	MeasuredAt time.Time `json:"measuredAt"`
}

// Report is what the agent on one Pi answers.
type Report struct {
	Node string `json:"node"`
	// By the name of the PersistentVolume
	Volumes map[string]Size `json:"volumes"`
}

// Measure adds up the space that everything in a folder takes on the disk. A file that is
// deleted while this runs is not an error, since databases do that all the time.
func Measure(ctx context.Context, folder string) (int64, error) {
	type file struct{ device, inode uint64 }
	seen := map[file]bool{}
	var total int64
	err := filepath.WalkDir(folder, func(path string, entry fs.DirEntry, err error) error {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		if err != nil {
			if os.IsNotExist(err) && path != folder {
				return nil
			}
			return err
		}
		info, err := entry.Info()
		if os.IsNotExist(err) {
			return nil
		}
		if err != nil {
			return err
		}
		stat, ok := info.Sys().(*syscall.Stat_t)
		if !ok {
			total += info.Size()
			return nil
		}
		// A file with two names takes up its space once
		if stat.Nlink > 1 && !entry.IsDir() {
			key := file{uint64(stat.Dev), stat.Ino}
			if seen[key] {
				return nil
			}
			seen[key] = true
		}
		total += stat.Blocks * 512
		return nil
	})
	return total, err
}

// VolumeName turns a folder of local-path, pvc-<uid>_<namespace>_<claim>, into the name of the
// PersistentVolume.
func VolumeName(folder string) (string, bool) {
	name, _, found := strings.Cut(folder, "_")
	return name, found && strings.HasPrefix(name, "pvc-")
}

// RunAgent measures every volume in root at each interval, and serves the results.
func RunAgent(ctx context.Context, root, node, address string, interval time.Duration) error {
	var lock sync.RWMutex
	report := Report{Node: node, Volumes: map[string]Size{}}

	scan := func() {
		entries, err := os.ReadDir(root)
		// The folder does not exist until the first claim on this Pi
		if err != nil && !os.IsNotExist(err) {
			slog.Error("Cannot read the volumes", "error", err)
			return
		}
		volumes := map[string]Size{}
		for _, entry := range entries {
			name, ok := VolumeName(entry.Name())
			if !ok || !entry.IsDir() {
				continue
			}
			bytes, err := Measure(ctx, filepath.Join(root, entry.Name()))
			if err != nil {
				// Left out, so the operator reports it as unknown instead of as too small
				slog.Error("Cannot measure a volume", "volume", entry.Name(), "error", err)
				continue
			}
			volumes[name] = Size{Bytes: bytes, MeasuredAt: time.Now().UTC().Truncate(time.Second)}
		}
		lock.Lock()
		report.Volumes = volumes
		lock.Unlock()
	}

	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusOK) })
	mux.HandleFunc("GET /volumes", func(w http.ResponseWriter, _ *http.Request) {
		lock.RLock()
		defer lock.RUnlock()
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(report)
	})
	server := &http.Server{Addr: address, Handler: mux, ReadHeaderTimeout: 5 * time.Second}
	go func() {
		for {
			scan()
			select {
			case <-ctx.Done():
				_ = server.Close()
				return
			case <-time.After(interval):
			}
		}
	}()
	slog.Info("Measuring volumes", "root", root, "node", node, "interval", interval.String())
	if err := server.ListenAndServe(); err != http.ErrServerClosed {
		return err
	}
	return nil
}
