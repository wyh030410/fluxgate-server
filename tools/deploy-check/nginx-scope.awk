# nginx-scope.awk (security R1, PR #45): the effective forwarding scope of the
# cutover sites, read from `nginx -T` output rather than from the source files.
#   nginx -T | awk -v ROOTS=/etc/nginx/conf.d/fluxgate.conf,/etc/nginx/conf.d/pool.conf -f nginx-scope.awk
# It rebuilds each root file with its includes expanded from the dump itself, then
# walks the blocks and prints one line per
#   forwarding directive (any *_pass)   server|block path|directive
#   error_page, rewrite                 server|block path|the directive
#   named location                      server|location @x|named-location
#   include not present in the dump     server|-|missing-include <path>
# where server is "<server_name> <first listen>" of the enclosing server block.
#
#   awk -v MODE=stmts -f nginx-scope.awk file.conf
# prints the statements of a plain config file, one per line, for check.sh.
#
# R1b: the file is cut into statements by the nginx tokenizer rules, not by lines,
# so a directive split across lines ("include\n  x.conf\n  ;") is one statement.
# As in ngx_conf_read_token, "#" starts a comment and a quote starts a quoted
# string only at the start of a token ("a#b" and "a'b" are plain tokens), and a
# backslash escapes the next character in and out of quotes.
/^# configuration file / && MODE != "stmts" { f = $4; sub(/:$/, "", f); cur = f; nl[f] = 0; next }
MODE != "stmts" && cur != "" { L[cur, ++nl[cur]] = $0 }
MODE == "stmts" { ALL = ALL $0 "\n" }

function trim(s) { gsub(/[ \t\n\r]+/, " ", s); sub(/^ /, "", s); sub(/ $/, "", s); return s }
# One statement per line, each ending in ";", " {" or "}" (a trailing unterminated
# fragment is printed as it is; nginx itself rejects such a file).
function stmts(s,   i, c, q, esc, sp, cm, st, o) {
  q = ""; esc = 0; sp = 1; cm = 0; st = ""; o = ""
  for (i = 1; i <= length(s); i++) {
    c = substr(s, i, 1)
    if (cm) { if (c == "\n") { cm = 0; sp = 1 }; continue }
    if (esc) { st = st c; esc = 0; continue }
    if (c == "\\") { st = st c; esc = 1; sp = 0; continue }
    if (q != "") { st = st c; if (c == q) q = ""; continue }
    if (c ~ /[ \t\r\n]/) { st = st " "; sp = 1; continue }
    if (sp && c == "#") { cm = 1; continue }
    if (sp && (c == "\"" || c == "'")) { q = c; st = st c; sp = 0; continue }
    if (c == ";") { o = o trim(st) ";\n"; st = ""; sp = 1; continue }
    if (c == "{") { o = o trim(st) " {\n"; st = ""; sp = 1; continue }
    if (c == "}") { if (trim(st) != "") o = o trim(st) "\n"; o = o "}\n"; st = ""; sp = 1; continue }
    st = st c; sp = 0
  }
  if (trim(st) != "") o = o trim(st) "\n"
  return o
}
function expand(f, depth,   i, t, n, a, k, inc, out) {
  if (depth > 20) return "include-loop;\n"
  t = ""
  for (i = 1; i <= nl[f]; i++) t = t L[f, i] "\n"
  n = split(stmts(t), a, "\n"); out = ""
  for (k = 1; k <= n; k++) {
    if (a[k] ~ /^include( |;|$)/) {
      inc = a[k]; sub(/^include ?/, "", inc); sub(/;$/, "", inc); inc = trim(inc); gsub(/["']/, "", inc)
      if (inc !~ /^\//) inc = "/etc/nginx/" inc
      out = out ((inc in nl) ? expand(inc, depth + 1) : "missing-include " inc ";\n")
    } else if (a[k] != "") out = out a[k] "\n"
  }
  return out
}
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
  else if (d ~ /^include-loop/) rec("-|" d)
}
function parse(t,   n, a, k, s, h, depth) {
  depth = 0; srv = 0; sdepth = -1
  n = split(t, a, "\n")
  for (k = 1; k <= n; k++) {
    s = a[k]
    if (s ~ / ?\{$/) {
      h = s; sub(/ ?\{$/, "", h); depth++; H[depth] = h
      if (h == "server") { nsrv++; srv = nsrv; sdepth = depth }
      else if (h ~ /^location ?@/) rec(path(depth) "|named-location")
    } else if (s == "}") { if (depth == sdepth) { srv = 0; sdepth = -1 }; depth-- }
    else if (s ~ /;$/) { sub(/;$/, "", s); handle(trim(s), depth) }
    else if (s != "") rec(path(depth) "|unterminated " s)
  }
}
END {
  if (MODE == "stmts") { printf "%s", stmts(ALL); exit }
  nr = split(ROOTS, r, ",")
  for (j = 1; j <= nr; j++) { if (!(r[j] in nl)) print "-|-|missing-root " r[j]; else parse(expand(r[j], 0)) }
  for (j = 1; j <= nrec; j++) print (RS_[j] ? SN[RS_[j]] " " LI[RS_[j]] : "-") "|" RL[j]
}
