// Package probe tries to reach the internet from inside a pod, without the VPN.
package probe

import (
	"context"
	"encoding/json"
	"net"
	"os"
	"time"
)

// Result is left in the termination message of the pod.
type Result struct {
	// Whether the pod's network worked at all. If not, not reaching the internet means nothing.
	Network bool `json:"network"`
	// What it reached without the VPN.
	Reached []string `json:"reached,omitempty"`
}

// Direct returns the targets that answer without a proxy.
func Direct(ctx context.Context, targets []string) []string {
	var reached []string
	for _, target := range targets {
		if connects(ctx, "tcp", target) {
			reached = append(reached, "tcp "+target)
		}
		host, _, err := net.SplitHostPort(target)
		if err == nil && answersDNS(ctx, net.JoinHostPort(host, "53")) {
			reached = append(reached, "udp "+net.JoinHostPort(host, "53"))
		}
	}
	return reached
}

func connects(ctx context.Context, network, address string) bool {
	dialer := net.Dialer{Timeout: 4 * time.Second}
	conn, err := dialer.DialContext(ctx, network, address)
	if err != nil {
		return false
	}
	_ = conn.Close()
	return true
}

// A lookup of the root name servers. Any answer means that UDP gets out too.
var dnsQuery = []byte{0x48, 0x43, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 2, 0, 1}

func answersDNS(ctx context.Context, address string) bool {
	dialer := net.Dialer{Timeout: 3 * time.Second}
	conn, err := dialer.DialContext(ctx, "udp", address)
	if err != nil {
		return false
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(3 * time.Second))
	if _, err := conn.Write(dnsQuery); err != nil {
		return false
	}
	answer := make([]byte, 512)
	n, err := conn.Read(answer)
	return err == nil && n > 12 && answer[0] == dnsQuery[0] && answer[1] == dnsQuery[1]
}

// Run waits until the rules for a new pod are in place, tries everything, and writes the result.
func Run(ctx context.Context, inside string, targets []string, settle time.Duration, output string) error {
	time.Sleep(settle)
	result := Result{Network: connects(ctx, "tcp", inside), Reached: Direct(ctx, targets)}
	data, err := json.Marshal(result)
	if err != nil {
		return err
	}
	_, _ = os.Stdout.Write(append(data, '\n'))
	return os.WriteFile(output, data, 0o644)
}
