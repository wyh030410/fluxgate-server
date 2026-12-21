# nginx-scope.awk (security R1, PR #45): the effective forwarding scope of the
# cutover sites, read from `nginx -T` output rather than from the source files.
#   nginx -T | awk -v ROOTS=/etc/nginx/conf.d/fluxgate.conf,/etc/nginx/conf.d/pool.conf -f nginx-scope.awk
# It rebuilds each root file with its includes expanded from the dump itself, then
# walks the blocks (quotes and comments respected) and prints one line per
#   forwarding directive (any *_pass)   server|block path|directive
#   error_page, rewrite                 server|block path|the directive
#   named location                      server|location @x|named-location
#   include not present in the dump     server|-|missing-include <path>
# where server is "<server_name> <first listen>" of the enclosing server block.
/^# configuration file / { f = $4; sub(/:$/, "", f); cur = f; nl[f] = 0; next }
cur != "" { L[cur, ++nl[cur]] = $0 }

function stripc(s,   i, c, q, o) {
  q = ""; o = ""
  for (i = 1; i <= length(s); i++) {
    c = substr(s, i, 1)
    if (q == "" && c == "#") break
    if (q == "" && (c == "'" || c == "\"")) q = c
    else if (q != "" && c == q && substr(s, i - 1, 1) != "\\") q = ""
    o = o c
  }
  return o
}
function expand(f, depth,   i, line, out, inc, pre) {
  if (depth > 20) return "include-loop;"
  out = ""
  for (i = 1; i <= nl[f]; i++) {
    line = stripc(L[f, i])
    while (match(line, /(^|[ \t{;])include[ \t]+[^;]+;/)) {
      pre = substr(line, 1, RSTART - 1)
      inc = substr(line, RSTART, RLENGTH); sub(/^[ \t{;]?include[ \t]+/, "", inc); sub(/;$/, "", inc)
      if (substr(line, RSTART, 1) ~ /[{;]/) pre = pre substr(line, RSTART, 1)
      line = substr(line, RSTART + RLENGTH)
      if (inc !~ /^\//) inc = "/etc/nginx/" inc
      out = out pre "\n" ((inc in nl) ? expand(inc, depth + 1) : "missing-include " inc ";") "\n"
    }
    out = out line "\n"
  }
  return out
}
function trim(s) { gsub(/[ \t\n\r]+/, " ", s); sub(/^ /, "", s); sub(/ $/, "", s); return s }
function path(d,   k, p) {
  p = ""
  for (k = sdepth + 1; k <= d; k++) p = p (p == "" ? "" : " > ") H[k]
  return p == "" ? "-" : p
}
function rec(s) { nrec++; RS_[nrec] = srv; RL[nrec] = s }
function handle(d, depth) {
  if (d == "") return
  if (srv && d ~ /^server_name /) { if (SN[srv] == "") SN[srv] = substr(d, 13) }
  else if (srv && d ~ /^listen /) { if (LI[srv] == "") { split(d, a, " "); LI[srv] = a[2] } }
  else if (d ~ /^[a-z_]+_pass( |$)/) rec(path(depth) "|" d)
  else if (d ~ /^error_page /) rec(path(depth) "|" d)
  else if (d ~ /^rewrite /) rec(path(depth) "|" d)
  else if (d ~ /^missing-include /) rec("-|" d)
}
function parse(t,   i, c, q, st, depth, h) {
  q = ""; st = ""; depth = 0; srv = 0; sdepth = -1
  for (i = 1; i <= length(t); i++) {
    c = substr(t, i, 1)
    if (q != "") { st = st c; if (c == q && substr(t, i - 1, 1) != "\\") q = ""; continue }
    if (c == "'" || c == "\"") { q = c; st = st c; continue }
    if (c == "{") {
      h = trim(st); st = ""; depth++; H[depth] = h
      if (h == "server") { nsrv++; srv = nsrv; sdepth = depth }
      else if (h ~ /^location[ ]*@/) rec(path(depth) "|named-location")
      continue
    }
    if (c == "}") { if (depth == sdepth) { srv = 0; sdepth = -1 }; depth--; st = ""; continue }
    if (c == ";") { handle(trim(st), depth); st = ""; continue }
    st = st c
  }
}
END {
  nr = split(ROOTS, r, ",")
  for (j = 1; j <= nr; j++) { if (!(r[j] in nl)) print "-|-|missing-root " r[j]; else parse(expand(r[j], 0)) }
  for (j = 1; j <= nrec; j++) print (RS_[j] ? SN[RS_[j]] " " LI[RS_[j]] : "-") "|" RL[j]
}
