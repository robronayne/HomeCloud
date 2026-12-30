package volumes

import (
	"context"
	"os"
	"path/filepath"
	"testing"
)

func TestMeasure(t *testing.T) {
	folder := t.TempDir()
	file := filepath.Join(folder, "data")
	if err := os.WriteFile(file, make([]byte, 1<<20), 0o600); err != nil {
		t.Fatal(err)
	}
	before, err := Measure(context.Background(), folder)
	if err != nil || before < 1<<20 || before > 2<<20 {
		t.Fatalf("1 MiB is measured as %d (%v)", before, err)
	}
	if err := os.Link(file, filepath.Join(folder, "same")); err != nil {
		t.Fatal(err)
	}
	if after, _ := Measure(context.Background(), folder); after-before > 1<<19 {
		t.Errorf("a second name for the same file counts as %d more", after-before)
	}
	if _, err := Measure(context.Background(), filepath.Join(folder, "missing")); err == nil {
		t.Error("a missing folder is measured as empty")
	}
}

func TestVolumeName(t *testing.T) {
	if name, ok := VolumeName("pvc-1a2b_monitoring_loki"); !ok || name != "pvc-1a2b" {
		t.Errorf("got %q %v", name, ok)
	}
	for _, other := range []string{"lost+found", "pvc-1a2b", "backup_old"} {
		if _, ok := VolumeName(other); ok {
			t.Errorf("%s is not a volume", other)
		}
	}
}
