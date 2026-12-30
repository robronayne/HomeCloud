#!/bin/bash
# Makes the break-glass sheet, ready to print, with the two secrets that are on this Mac filled
# in. The rest you write by hand. See break-glass.md
#
#   runbooks/break-glass-sheet.sh          # ~/.homecloud/break-glass-sheet.html
set -euo pipefail

key_file=${KEY_FILE:-$HOME/.homecloud/vaultwarden-backup-key.txt}
ansible_file=${ANSIBLE_FILE:-$HOME/.vault_password_file}
sheet=${SHEET:-$HOME/.homecloud/break-glass-sheet.html}

escape() { sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }

key=$(grep '^AGE-SECRET-KEY-' "$key_file" | escape) || {
  echo "There is no key in $key_file" >&2
  exit 1
}
ansible=$(escape < "$ansible_file") || exit 1

# Only you can read the file
umask 077
rm -f "$sheet"
cat > "$sheet" <<HTML
<!DOCTYPE html>
<html lang="en">
<meta charset="utf-8">
<title>Break-glass sheet</title>
<style>
  @page { margin: 14mm; }
  body { font: 11pt/1.35 Helvetica, Arial, sans-serif; color: #000; background: #fff; max-width: 182mm; margin: 0 auto; }
  h1 { font-size: 17pt; margin: 0; }
  h2 { font-size: 11.5pt; margin: 4.5mm 0 1mm; }
  p { margin: 1mm 0; }
  code { font: 11pt/1.5 Menlo, monospace; overflow-wrap: anywhere; }
  .secret { display: block; border: 1pt solid #000; padding: 2mm; }
  .line { display: flex; align-items: flex-end; gap: 3mm; height: 8mm; }
  .line::after { content: ""; flex: 1; border-bottom: 0.7pt solid #000; }
  .small { font-size: 9.5pt; }
  section { break-inside: avoid; }
</style>
<h1>HomeCloud break-glass sheet</h1>
<p>Made on $(date +%F). Keep it locked away. Never photograph it.</p>

<section><h2>1. Vaultwarden</h2>
<div class="line">My email</div>
<div class="line">My master password</div>
<div class="line">The cluster's email</div>
<div class="line">The cluster's master password</div></section>

<section><h2>2. The key that opens the backups</h2>
<code class="secret">$key</code>
<p class="small">Only capital letters and digits. After KEY-1 there is never a B, I, O or 1: a round one is a zero, and a straight one is an L.</p></section>

<section><h2>3. AWS, where the backups are</h2>
<div class="line">Email</div>
<div class="line">Password</div>
<div class="line">Setup key of the two-step login</div>
<p class="small">Buckets: <b>homecloud-prod-vault-1-700ceef7</b> in us-west-1, <b>homecloud-prod-vault-2-700ceef7</b> in us-west-2.<br>
File in both: <b>vaultwarden/vaultwarden.tar.age</b></p></section>

<section><h2>4. GitHub, where the instructions are</h2>
<div class="line">Username and password</div>
<div class="line">Recovery codes</div>
<div class="line"></div></section>

<section><h2>5. Tailscale, to get in from outside</h2>
<div class="line">Account I sign in with, and its password</div>
<div class="line">Recovery codes</div>
<div class="line"></div></section>

<section><h2>6. Ansible Vault password</h2>
<code class="secret">$ansible</code></section>

<section><h2>To get the passwords back</h2>
<p>Follow <b>github.com/robronayne/HomeCloud</b>, file <b>runbooks/vaultwarden-restore.md</b>. In short: download the file from either bucket,
save the key above as key.txt, and run <code>age -d -i key.txt vaultwarden.tar.age | tar -x</code></p></section>
</html>
HTML

echo "Made $sheet"
echo "Print it, fill in the rest by hand, then delete it: rm $sheet"
