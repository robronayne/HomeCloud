"""Writes the settings of Headscale from the real ones of the tailnet, in tailscale/."""
import json, re

def hujson(text):
    """JSON with comments and commas at the end, which is what Tailscale uses."""
    # A comment can hold quotes, and a string can hold slashes, so both are matched together
    text = re.sub(r'("(?:\\.|[^"\\])*")|//[^\n]*|/\*.*?\*/', lambda m: m[1] or "", text, flags=re.S)
    return json.loads(re.sub(r'("(?:\\.|[^"\\])*")|,(?=\s*[}\]])', lambda m: m[1] or "", text))

real = hujson(open("/internet-policy.hujson").read().replace("${owner}", "owner@"))
# Headscale has no shared devices, and does not know these tests. bin/qa check tries the same things
# with real connections instead
policy = {k: v for k, v in real.items() if k in ("tagOwners", "autoApprovers", "acls", "ssh")}
for rule in policy["acls"]:
    rule["src"] = [who for who in rule["src"] if who != "autogroup:shared"]
json.dump(policy, open("/etc/headscale/policy.json", "w"), indent=1)

# By hand, since the number of a region cannot be a string
open("/etc/headscale/derp.yaml", "w").write("""regions:
  900:
    regionid: 900
    regioncode: sim
    regionname: Simulation
    nodes:
      - {name: 900a, regionid: 900, hostname: login.sim, derpport: 8443, stunport: 3478, insecurefortests: true}
""")
json.dump({
    "server_url": "https://login.sim:8443", "listen_addr": "0.0.0.0:8080", "metrics_listen_addr": "127.0.0.1:9090",
    "grpc_listen_addr": "127.0.0.1:50443", "unix_socket": "/var/run/headscale.sock", "unix_socket_permission": "0700",
    "noise": {"private_key_path": "/var/lib/headscale/noise.key"},
    "prefixes": {"v4": "100.64.0.0/10", "v6": "fd7a:115c:a1e0::/48"},
    "derp": {"server": {"enabled": True, "region_id": 900, "region_code": "sim", "region_name": "Simulation", "stun_listen_addr": "0.0.0.0:3478",
                        "private_key_path": "/var/lib/headscale/derp.key", "automatically_add_embedded_derp_region": False, "verify_clients": False},
             "urls": [], "paths": ["/etc/headscale/derp.yaml"], "auto_update_enabled": False},
    "disable_check_updates": True, "logtail": {"enabled": False},
    "database": {"type": "sqlite", "sqlite": {"path": "/var/lib/headscale/db.sqlite", "write_ahead_log": False}},
    "policy": {"mode": "file", "path": "/etc/headscale/policy.json"}, "log": {"level": "warn"},
    # As in tailscale/main.tf
    "dns": {"magic_dns": True, "base_domain": "tailnet.sim", "override_local_dns": False,
            "nameservers": {"global": [], "split": {"homecloud.internal": ["10.43.0.10"]}}},
}, open("/etc/headscale/config.yaml", "w"), indent=1)
