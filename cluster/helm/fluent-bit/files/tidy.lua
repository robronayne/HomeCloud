-- Gives every log line the same labels, whatever service it comes from:
--   service  the Helm release, or the systemd service
--   job      the container, "access" for Traefik's log of web requests, or "host" for what Handrail
--            did on a machine
--   level    DEBUG, INFO, WARNING, ERROR, or UNKNOWN
-- The postgres Pi uses this file too, through the fluent_bit Ansible role, and so does the
-- WSL VM, through the monitoring role in vm/ansible.

local LEVELS = {
  TRACE = "DEBUG", DEBUG = "DEBUG", DBG = "DEBUG",
  INFO = "INFO", INF = "INFO", LOG = "INFO", NOTICE = "INFO", D = "DEBUG", I = "INFO",
  WARNING = "WARNING", WARN = "WARNING", WRN = "WARNING", W = "WARNING",
  ERROR = "ERROR", ERR = "ERROR", E = "ERROR", F = "ERROR",
  FATAL = "ERROR", CRITICAL = "ERROR", PANIC = "ERROR",
  EMERGENCY = "ERROR", ALERT = "ERROR", INFORMATIONAL = "INFO",
}

local SERVICE_NAMES = {
  ["traefik-kube-system"] = "traefik",
  ["kube-dns"] = "coredns",
  ["networking"] = "tailscale",
  ["cilium-agent"] = "cilium",
  ["cilium-operator"] = "cilium",
}

-- Harmless lines that repeat forever
local NOISE = {
  "No files matching import glob pattern: /etc/coredns/custom/",
  "netstack: UDP session between",  -- Tailscale, for every DNS lookup
  "has no episode number. Skipping.",  -- Ombi, for every extra and special in Emby
}

local function clean(text)
  text = text:gsub("\27%[[%d;]*m", "")  -- Terminal colors
  text = text:gsub("([Pp][Aa][Ss][Ss][Ww][Oo][Rr][Dd]%s+)'[^']*'", "%1'***'")  -- SQL passwords
  text = text:gsub("([Aa][Pp][Ii]_?[Kk][Ee][Yy]=)[^&%s\"']+", "%1***")  -- Keys in web addresses
  text = text:gsub("([Tt]oken=)[^&%s\"']+", "%1***")
  text = text:gsub("(password is provided for this session: )%S+", "%1***")  -- qBittorrent
  return (text:gsub("%s+$", ""))
end

local function is_noise(text)
  if text == "" then return true end
  for _, pattern in ipairs(NOISE) do
    if text:find(pattern, 1, true) then return true end
  end
  -- Garage logs each request, and Loki makes many. Failed ones are kept
  if text:find("%) %u+ /loki[/?]") and not text:find("error ", 1, true) then return true end
  -- Traefik logs each delivery of logs from the machines outside Kubernetes
  if text:find('"RequestPath":"/loki/api/v1/push"', 1, true) and text:find('"DownstreamStatus":2', 1, true) then
    return true
  end
  return false
end

-- Each service writes its level differently, so try the usual ways in turn
local function find_level(text)
  local start = text:sub(1, 300)
  local word = start:match('"level":%s*"(%a+)') or start:match("level=(%a+)") or start:match("lvl=(%a+)")
    or text:match('"priority":%s*"(%a+)"')  -- Falco, after a description of any length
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
  local priority = tonumber(record.PRIORITY) or 6
  local service, job
  if record.SYSLOG_IDENTIFIER == "homecloud-handrail" then
    service, job = "handrail", "host"  -- What a button of Handrail did on this machine
  elseif record._TRANSPORT == "kernel" then
    -- Mostly about the network of each pod that starts. Trouble with a disk is a warning or worse,
    -- except when a USB drive goes away. The alert is in the rules of the loki chart
    if priority > 4 and not text:find("USB disconnect", 1, true) then return -1, 0, 0 end
    service = "kernel"
  else
    service = record.service or (record._SYSTEMD_UNIT or "unknown"):gsub("%.service$", "")
  end
  local fallback = priority <= 3 and "ERROR" or priority == 4 and "WARNING" or "INFO"
  return 2, timestamp, {
    message = text,
    service = service,
    job = job or service,
    level = find_level(text) or fallback,
    node = os.getenv("NODE_NAME"),
  }
end

-- ------------------------------------------------------------------------------
-- Docker containers on the WSL VM
-- ------------------------------------------------------------------------------
-- How the services there write their level, such as "[Info] ", "fail: " and "Error App: "
local DOCKER_LEVELS = {
  trace = "DEBUG", trce = "DEBUG", debug = "DEBUG", dbug = "DEBUG", t = "DEBUG", d = "DEBUG",
  info = "INFO", i = "INFO",
  warn = "WARNING", warning = "WARNING", w = "WARNING",
  error = "ERROR", fail = "ERROR", fatal = "ERROR", crit = "ERROR", e = "ERROR", f = "ERROR",
}

local function find_docker_level(text)
  local word = text:match("^%[(%a+)%] ")       -- Sonarr, Radarr, Prowlarr: [Info] RssSyncService
    or text:match("^(%a+): ")                  -- Ombi: fail: Ombi.Api
    or text:match("^[%w_]+: (%a+): ")          -- pg_dump: error: connection
    or text:match("^(%a+) [%w%.]+: ")          -- Emby: Info App: Starting
    or text:sub(1, 80):match(" %[(%a)%] ")     -- Gitea: HTTPRequest [I] router
  return word and DOCKER_LEVELS[word:lower()] or find_level(text)
end

-- Docker names each log file after the container's ID. The name is in a file beside it.
local containers = {}

local function find_container(path)
  local folder = path:match("^(.*)/") or ""
  if containers[folder] then return containers[folder] end
  local file = io.open(folder .. "/config.v2.json", "r")
  if not file then return { service = "unknown", job = "unknown" } end
  local config = file:read("*a")
  file:close()
  local name = config:match('"Name":"/([^"]+)"') or "unknown"
  local project = config:match('"com%.docker%.compose%.project":"([^"]+)"')
  local container = { service = name, job = config:match('"com%.docker%.compose%.service":"([^"]+)"') or name }
  -- immich_server, immich_redis and so on are all one service
  if project and name:sub(1, #project + 1) == project .. "_" then container.service = project end
  containers[folder] = container
  return container
end

function tidy_docker(tag, timestamp, record)
  local text = clean(record.log or "")
  local container = find_container(record.file or "")
  -- Ombi writes the level and the message on two lines. This makes them one
  if text:find("^%l%l%l%l: [%w%._]+%[%d+%]$") then
    container.header = text
    return -1, 0, 0
  elseif container.header then
    if text:find("^%s") then text = container.header .. " " .. text:gsub("^%s+", "") end
    container.header = nil
  end
  if is_noise(text) then return -1, 0, 0 end
  local level = find_docker_level(text)
  if level then
    container.level = level
  elseif text:find("^%s") then
    level = container.level  -- The rest of the message on the line before
  end
  return 2, timestamp, {
    message = text,
    service = container.service,
    job = container.job,
    level = level or "UNKNOWN",
    node = os.getenv("NODE_NAME"),
  }
end
