# A stored production value can be older than the rule it must follow. On 26 Dec 2026 the first live start was
# refused: database-url was written on 15 Nov, the certificate file it must name changed on 18 Nov (#919), and
# nobody wrote the value again. This check compares DATES only. It never reads a value.
#
# When a change alters the form of a stored value, set that value's date here, in the same pull request.
# Format: <secret name after "osra-production/"> <earliest valid write, UTC> <why>
secret_rule_dates() {
  cat <<'T'
database-url 2026-11-19T00:00:00Z #919: sslcert names the single eu-central-1 root
jwt-secret 2026-11-15T00:00:00Z first rotation, out of Terraform state
internal-hmac-secret 2026-11-15T00:00:00Z first rotation, out of Terraform state
vault-key 2026-11-15T00:00:00Z first rotation, out of Terraform state
api-db-password 2026-11-15T00:00:00Z first rotation, out of Terraform state
redis-auth-token 2026-11-15T00:00:00Z first rotation, out of Terraform state
redis-url 2026-11-15T00:00:00Z first rotation, out of Terraform state
T
}

# check_secret_dates: reads "<full name><TAB><last changed date>" lines on stdin (aws ... --output text).
# Returns 1, naming each value, when one is missing, has no readable date or is older than its rule.
check_secret_dates() {
  local have bad=0 name from why got got_s from_s
  have=$(tr -d '\r')
  while read -r name from why; do
    got=$(printf '%s\n' "$have" | awk -F'\t' -v n="osra-production/$name" '$1 == n { print $2 }')
    from_s=$(date -d "$from" +%s)
    if [ -z "$got" ] || ! got_s=$(date -d "$got" +%s 2>/dev/null); then
      echo "    $name: no stored value found" >&2; bad=1
    elif [ "$got_s" -lt "$from_s" ]; then
      echo "    $name: written $got, but its rule changed after that ($why)" >&2; bad=1
    fi
  done < <(secret_rule_dates)
  if [ "$bad" = 0 ]; then echo "    stored values: none is older than its rule"; fi
  return "$bad"
}
