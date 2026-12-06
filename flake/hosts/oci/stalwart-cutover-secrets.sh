# Secret-bearing operations of the 0.15 -> 0.16 cutover, printed as NDJSON on stdout. Nothing is written to disk.
# Usage: stalwart-cutover-secrets <settings.json from the 0.15 dump> | stalwart-cli apply --stdin
settings=${1:?usage: stalwart-cutover-secrets <settings.json>}
admin_pw_file=${ADMIN_PW_FILE:-/run/secrets/stalwart_admin_password}
domain=${DOMAIN:-hydroakri.cc}
route=oci-email-delivery

jq -e --arg r "queue.route.$route" 'has($r + ".auth.username") and has($r + ".auth.secret")' "$settings" >/dev/null ||
  {
    echo "no relay credentials for route $route in $settings" >&2
    exit 1
  }
[ -s "$admin_pw_file" ] || {
  echo "admin password file missing or empty: $admin_pw_file" >&2
  exit 1
}

jq -cn --slurpfile s "$settings" --rawfile pw "$admin_pw_file" \
  --arg r "queue.route.$route" --arg name "$route" --arg domain "$domain" '
  $s[0] as $set
  | ($pw | rtrimstr("\n")) as $adminpw
  | {"@type": "upsert", "object": "Domain", "matchOn": ["name"], "value": {"dom": {"name": $domain}}},
    {"@type": "upsert", "object": "MtaRoute", "matchOn": ["name"], "value": {"relay": {
      "@type": "Relay", "name": $name,
      "authUsername": $set[$r + ".auth.username"],
      "authSecret": {"@type": "Value", "secret": $set[$r + ".auth.secret"]}}}},
    {"@type": "create", "object": "Account", "value": {"admin": {
      "@type": "User", "name": "admin", "domainId": "#dom",
      "credentials": {"0": {"@type": "Password", "secret": $adminpw}},
      "roles": {"@type": "Admin"}}}}
'
