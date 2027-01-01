# Runs inside the final image, see bin/test. Opens the pages the way Traefik does: over http, and
# saying that it was https. Nothing that the pages ask for answers here, and they have to open anyway
require "net/http"

HOST = "handrail.homecloud.internal"
$cookie = nil

def ask(request, host: HOST, proto: "https")
  request["Host"] = host
  request["X-Forwarded-Proto"] = proto
  request["Origin"] = "https://#{host}"
  request["Cookie"] = $cookie if $cookie
  Net::HTTP.start("127.0.0.1", 3000, read_timeout: 30) { |http| http.request(request) }.tap do |response|
    $cookie = response["Set-Cookie"].split(";").first if response["Set-Cookie"]
  end
end

def get(path, **options) = ask(Net::HTTP::Get.new(path), **options)

def expect(what, wanted, got)
  puts "#{wanted == got ? 'ok     ' : 'FAILED '} #{what}: #{got}"
  exit 1 unless wanted == got
end

started = 30.times.any? do
  get("/up", host: "10.42.0.9", proto: "http").code == "200"
rescue SystemCallError
  sleep 1
  false
end
expect "it starts, and answers Kubernetes over http", true, started
expect "Prometheus can read its metrics", "200", get("/metrics", host: "10.42.0.9:3000", proto: "http").code
expect "another name", "403", get("/login", host: "evil.example").code
expect "without https", "301", get("/login", proto: "http").code
expect "without a login", "https://#{HOST}/login", get("/settings")["Location"]

def sign_in(password)
  token = get("/login").body[/name="authenticity_token" value="([^"]+)"/, 1]
  request = Net::HTTP::Post.new("/login")
  request.set_form_data("password" => password, "authenticity_token" => token)
  ask(request).code
end
expect "a wrong password", "401", sign_in("wrong")
expect "the right one", "302", sign_in(ENV.fetch("HANDRAIL_PASSWORD"))
page = get("/")
expect "/", "200", page.code
page.body.scan(%r{"(/assets/[^"]+)"}).flatten.uniq.each { |path| expect path, "200", get(path).code }
%w[/settings /runs].each { |path| expect path, "200", get(path).code }
%w[/runbooks /coverage /buttons /checks].each { |path| expect path, "404", get(path).code }
