-- Gives every log line the same labels, whatever service it comes from:
--   service  the Helm release, or the systemd service
--   job      the container, or "access" for Traefik's log of web requests
--   level    DEBUG, INFO, WARNING, ERROR, or UNKNOWN
-- The postgres Pi uses this file too, through the fluent_bit Ansible role.

local LEVELS = {
  TRACE = "DEBUG", DEBUG = "DEBUG", DBG = "DEBUG",
  INFO = "INFO", INF = "INFO", LOG = "INFO", NOTICE = "INFO", D = "DEBUG", I = "INFO",
  WARNING = "WARNING", WARN = "WARNING", WRN = "WARNING", W = "WARNING",
  ERROR = "ERROR", ERR = "ERROR", E = "ERROR", F = "ERROR",
  FATAL = "ERROR", CRITICAL = "ERROR", PANIC = "ERROR",
}

local SERVICE_NAMES = {
  ["traefik-kube-system"] = "traefik",
  ["kube-dns"] = "coredns",
  ["networking"] = "tailscale",
}

-- Harmless lines that repeat forever
local NOISE = {
  "No files matching import glob pattern: /etc/coredns/custom/",
  "netstack: UDP session between",  -- Tailscale, for every DNS lookup
}

local function clean(text)
  text = text:gsub("\27%[[%d;]*m", "")  -- Terminal colors
  text = text:gsub("([Pp][Aa][Ss][Ss][Ww][Oo][Rr][Dd]%s+)'[^']*'", "%1'***'")  -- SQL passwords
  return (text:gsub("%s+$", ""))
end

local function is_noise(text)
  if text == "" then return true end
  for _, pattern in ipairs(NOISE) do
    if text:find(pattern, 1, true) then return true end
  end
  -- Garage logs each request, and Loki makes many. Failed ones are kept
  if text:find("%) %u+ /loki[/?]") and not text:find("error ", 1, true) then return true end
  return false
end

-- Each service writes its level differently, so try the usual ways in turn
local function find_level(text)
  local start = text:sub(1, 300)
  local word = start:match('"level":%s*"(%a+)') or start:match("level=(%a+)") or start:match("lvl=(%a+)")
  if word and LEVELS[word:upper()] then return LEVELS[word:upper()] end
  word = start:match("^([DIWEF])%d%d%d%d ")  -- Kubernetes: E1228 05:50:44
  if word then return LEVELS[word] end
  for upper in start:sub(1, 120):gmatch("%f[%w]%u%u%u+%f[%W]") do
    if LEVELS[upper] then return LEVELS[upper] end
  end
  if start:find("^Traceback") or start:find("^panic:") then return "ERROR" end
  return nil
end

function tidy_pod(tag, timestamp, record)
  local pod = record.kubernetes or {}
  local labels = pod.labels or {}
  -- The importer in the loki chart already copies the scraper logs from Garage
  if labels["workflows.argoproj.io/workflow"] then return -1, 0, 0 end

  local text = clean(record.log or record.message or "")
  if is_noise(text) then return -1, 0, 0 end

  local service = labels["app.kubernetes.io/instance"] or labels["app.kubernetes.io/name"]
    or labels["k8s-app"] or labels["app"] or pod.container_name or "unknown"
  service = SERVICE_NAMES[service] or service
  -- k3s runs one of these for each port it opens on the Pis, with a random name
  if service:find("^svclb%-") then service = "k3s-load-balancer" end
  local job = pod.container_name
  local level = find_level(text)

  local status = service == "traefik" and tonumber(text:match('"DownstreamStatus":(%d+)'))
  if status then
    -- A check every minute for each service would be most of this log
    if status < 500 and text:find("Uptime-Kuma", 1, true) then return -1, 0, 0 end
    job = "access"
    level = status >= 500 and "ERROR" or status >= 400 and "WARNING" or "INFO"
  end

  return 2, timestamp, {
    message = text,
    service = service,
    job = job,
    level = level or "UNKNOWN",
    namespace = pod.namespace_name,
    node = os.getenv("NODE_NAME"),
    pod = pod.pod_name,
  }
end

function tidy_host(tag, timestamp, record)
  local text = clean(record.MESSAGE or record.log or "")
  if is_noise(text) then return -1, 0, 0 end
  local service = record.service or (record._SYSTEMD_UNIT or "unknown"):gsub("%.service$", "")
  local priority = tonumber(record.PRIORITY) or 6
  local fallback = priority <= 3 and "ERROR" or priority == 4 and "WARNING" or "INFO"
  return 2, timestamp, {
    message = text,
    service = service,
    job = service,
    level = find_level(text) or fallback,
    node = os.getenv("NODE_NAME"),
  }
end
