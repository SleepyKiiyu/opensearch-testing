#!/bin/sh
# 389-DS bootstrap - Argo CD PostSync Job. Idempotent: safe after every sync.
#  1. suffix/backend   2. security settings   3. tree + users + groups + sysaccounts
#  4. passwords from Vault (via the mounted Secret)   5. access control (ACIs)
set -eu
URI="ldaps://ldap.${NAMESPACE}.svc.cluster.local:636"
export LDAPTLS_CACERT=/ca/ca.crt LDAPTLS_REQCERT=demand HOME=/tmp
DM="cn=Directory Manager"
DMPW=$(cat /secrets/dm)
S="$SUFFIX"
log() { echo "==> $*"; }
lm()  { ldapmodify -H "$URI" -x -D "$DM" -y /secrets/dm "$@"; }
dsc() { dsconf -D "$DM" -w "$DMPW" "$URI" "$@"; }

log "waiting for $URI"
for i in $(seq 1 60); do ldapsearch -H "$URI" -x -s base -b "" namingContexts >/dev/null 2>&1 && break; sleep 5; done

# 1. backend + suffix entry --------------------------------------------------------
if dsc backend suffix list 2>/dev/null | grep -qi "$S"; then
  log "backend for $S exists"
else
  dsc backend create --suffix "$S" --be-name userroot --create-suffix && log "backend userroot ($S) created"
fi

# 2. security (dynamic settings) ---------------------------------------------------
# NOTE: no nsslapd-minssf: it also applies to the local LDAPI socket used by the container's
# startup/healthcheck (lower SSF) and would break restarts. Encryption is enforced instead by
# secure binds + LDAPS-only Services + NetworkPolicies.
dsc config replace nsslapd-require-secure-binds=on nsslapd-allow-anonymous-access=rootdse \
  >/dev/null && log "secure binds only, no anonymous reads"
current=$(dsc security get 2>/dev/null | awk -F': ' 'tolower($1)=="sslversionmin"{print $2}')
if [ "$current" != "$TLS_MIN" ]; then
  dsc security set --tls-protocol-min "$TLS_MIN" >/dev/null
  log "TLS minimum $current -> $TLS_MIN (needs a restart: deleting the pod, the StatefulSet recreates it)"
  NEED_RESTART=1
fi

# 3. tree (ignore "already exists" with -c) ------------------------------------------
lm -a -c >/dev/null 2>&1 <<EOF || true
dn: cn=accounts,$S
objectClass: top
objectClass: nsContainer
cn: accounts

dn: cn=users,cn=accounts,$S
objectClass: top
objectClass: nsContainer
cn: users

dn: cn=groups,cn=accounts,$S
objectClass: top
objectClass: nsContainer
cn: groups

dn: cn=etc,$S
objectClass: top
objectClass: nsContainer
cn: etc

dn: cn=sysaccounts,cn=etc,$S
objectClass: top
objectClass: nsContainer
cn: sysaccounts
EOF
log "tree cn=accounts / cn=etc ready"

# users: uid|givenName|sn|mail  (entry created once, attributes + password kept in sync)
while IFS='|' read -r uid gn sn mail; do
  [ -n "$uid" ] || continue
  dn="uid=$uid,cn=users,cn=accounts,$S"
  pw=$(cat "/secrets/user-$uid")
  lm -a -c >/dev/null 2>&1 <<EOF || true
dn: $dn
objectClass: top
objectClass: person
objectClass: organizationalPerson
objectClass: inetOrgPerson
uid: $uid
cn: $gn $sn
givenName: $gn
sn: $sn
mail: $mail
userPassword: $pw
EOF
  lm >/dev/null <<EOF
dn: $dn
changetype: modify
replace: cn
cn: $gn $sn
-
replace: mail
mail: $mail
-
replace: userPassword
userPassword: $pw
EOF
  log "user $uid"
done < /config/users.txt

# system accounts used by applications to search the directory
while read -r name; do
  [ -n "$name" ] || continue
  dn="uid=$name,cn=sysaccounts,cn=etc,$S"
  pw=$(cat "/secrets/sys-$name")
  lm -a -c >/dev/null 2>&1 <<EOF || true
dn: $dn
objectClass: top
objectClass: account
objectClass: simpleSecurityObject
uid: $name
userPassword: $pw
passwordExpirationTime: 20380119031407Z
nsIdleTimeout: 0
EOF
  lm >/dev/null <<EOF
dn: $dn
changetype: modify
replace: userPassword
userPassword: $pw
EOF
  log "sysaccount $name"
done < /config/sysaccounts.txt

# groups: cn|member1,member2 (membership is authoritative: replaced at every run)
while IFS='|' read -r cn members; do
  [ -n "$cn" ] || continue
  dn="cn=$cn,cn=groups,cn=accounts,$S"
  mlines=$(echo "$members" | tr ',' '\n' | sed "s/^/member: uid=/; s/\$/,cn=users,cn=accounts,$S/")
  printf 'dn: %s\nobjectClass: top\nobjectClass: groupOfNames\ncn: %s\n%s\n' "$dn" "$cn" "$mlines" | lm -a -c >/dev/null 2>&1 || true
  printf 'dn: %s\nchangetype: modify\nreplace: member\n%s\n' "$dn" "$mlines" | lm >/dev/null
  log "group $cn: $members"
done < /config/groups.txt

# 5. ACIs: sysaccounts may read identities; users may change their own password -------
lm -c >/dev/null 2>&1 <<EOF || true
dn: $S
changetype: modify
add: aci
aci: (targetattr="cn || uid || mail || givenName || sn || displayName || member || memberOf || objectClass")(version 3.0; acl "sysaccounts read identities"; allow (read, search, compare) userdn = "ldap:///uid=*,cn=sysaccounts,cn=etc,$S";)
aci: (targetattr="userPassword")(version 3.0; acl "self password change"; allow (write) userdn = "ldap:///self";)
EOF
log "ACIs in place"

if [ "${NEED_RESTART:-0}" = 1 ]; then
  python3 - <<'PY'
import json, os, ssl, urllib.request
ns = os.environ["NAMESPACE"]
tok = open("/var/run/secrets/kubernetes.io/serviceaccount/token").read()
ctx = ssl.create_default_context(cafile="/var/run/secrets/kubernetes.io/serviceaccount/ca.crt")
req = urllib.request.Request(f"https://kubernetes.default.svc/api/v1/namespaces/{ns}/pods/ldap-0",
                             method="DELETE", headers={"Authorization": f"Bearer {tok}"})
urllib.request.urlopen(req, context=ctx)
print("==> pod ldap-0 deleted (restart to apply TLS settings)")
PY
fi
log "done"
