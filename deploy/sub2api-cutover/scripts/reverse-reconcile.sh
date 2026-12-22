#!/usr/bin/env bash
# Per-user reconciliation of the reverse catch-up (security M3, N3), independent of
# the tool. Used by rollback.sh; the drill calls it directly for its counterexamples.
#   reverse-reconcile.sh users   N_BEFORE T_FINAL N_AFTER OUTDIR
#       mapped fields (t-user-ledger.sql vs newapi-user-ledger.sql): expected = T
#       final with "import" passwords replaced by N-old's own; observed = N-old after
#       the tool with used quota and consume-log rows as the change since N_BEFORE.
#       Writes reverse-expected.txt, reverse-observed.txt, reverse-reconcile.diff and
#       reverse-reconcile-fields.txt (user_ref field, no values).
#   reverse-reconcile.sh t-fixed T_OPEN_FIXED T_FINAL_FIXED OUTDIR
#       T-only fields (t-user-fixed.sql): unchanged since opening; a customer
#       registered on T carries the defaults row. Writes t-fixed.diff.
#   reverse-reconcile.sh n-fixed N_FIXED_BEFORE N_FIXED_AFTER OUTDIR
#       N-old-only fields (newapi-user-fixed.sql): the tool must not change them;
#       users it created must carry no subscription and no model limit. Writes n-fixed.diff.
# Exit 0 equal, 1 differences (one "user_ref field" line each on stdout), 64 usage.
set -Euo pipefail
mode=${1:-}
case "$mode" in
  users)
    [ $# = 5 ] || { echo "usage: $0 users N_BEFORE T_FINAL N_AFTER OUTDIR" >&2; exit 64; }
    nb=$2 tf=$3 na=$4 o=$5
    awk -F'|' -v OFS='|' -v E="$o/reverse-expected.txt" -v O="$o/reverse-observed.txt" '
      FILENAME == ARGV[1] { bu[$1] = $5; bl[$1] = $6; bp[$1] = $7; next }
      FILENAME == ARGV[2] { print $1, $2, $3, $4, $5, $6, ($7 == "import" ? (($1 in bp) ? bp[$1] : "missing") : $7) > E; next }
      { print $1, $2, $3, $4, $5 - (($1 in bu) ? bu[$1] : 0), $6 - (($1 in bl) ? bl[$1] : 0), $7 > O }
    ' "$nb" "$tf" "$na"
    [ -s "$o/reverse-expected.txt" ] || { echo "T per-user ledger is empty" >&2; exit 1; }
    diff "$o/reverse-expected.txt" "$o/reverse-observed.txt" > "$o/reverse-reconcile.diff"; rc=$?
    # name the differing fields per customer (no values)
    awk -F'|' '
      BEGIN { split("user_ref balance status keys charges charge_rows password", n, " ") }
      FILENAME == ARGV[1] { e[$1] = $0; next }
      { o[$1] = $0 }
      END {
        for (k in e) { if (!(k in o)) { print k, "missing_in_nold"; continue }
          split(e[k], a, "|"); split(o[k], b, "|"); for (i = 2; i <= 7; i++) if (a[i] != b[i]) print k, n[i] }
        for (k in o) if (!(k in e)) print k, "missing_on_t"
      }' "$o/reverse-expected.txt" "$o/reverse-observed.txt" | sort > "$o/reverse-reconcile-fields.txt"
    cat "$o/reverse-reconcile-fields.txt"
    exit $([ $rc = 0 ] && echo 0 || echo 1) ;;
  t-fixed)
    [ $# = 4 ] || { echo "usage: $0 t-fixed T_OPEN_FIXED T_FINAL_FIXED OUTDIR" >&2; exit 64; }
    awk -F'|' '
      BEGIN { split("user_ref user_concurrency user_rpm user_group user_subscriptions user_platform_quotas key_limits_t_only", n, " ") }
      FILENAME == ARGV[1] { if ($1 == "*default*") d = $0; else open[$1] = $0; next }
      $1 == "*default*" { next }
      { want = ($1 in open) ? open[$1] : d; split(want, a, "|"); split($0, b, "|")
        for (i = 2; i <= 7; i++) if (a[i] != b[i]) print $1, n[i] ($1 in open ? "" : " (registered on T, defaults expected)") }
    ' "$2" "$3" | sort > "$4/t-fixed.diff"
    cat "$4/t-fixed.diff"; [ ! -s "$4/t-fixed.diff" ] ;;
  n-fixed)
    [ $# = 4 ] || { echo "usage: $0 n-fixed N_FIXED_BEFORE N_FIXED_AFTER OUTDIR" >&2; exit 64; }
    awk -F'|' '
      BEGIN { split("user_ref user_group_nold user_subscriptions_nold key_model_limits", n, " ") }
      FILENAME == ARGV[1] { before[$1] = $0; next }
      { if ($1 in before) { split(before[$1], a, "|"); split($0, b, "|"); for (i = 2; i <= 4; i++) if (a[i] != b[i]) print $1, n[i] }
        else { if ($3 != "none" && $3 != "n/a") print $1, n[3] " (created by the tool)"; if ($4 != "none") print $1, n[4] " (created by the tool)" } }
      END { }
    ' "$2" "$3" | sort > "$4/n-fixed.diff"
    cat "$4/n-fixed.diff"; [ ! -s "$4/n-fixed.diff" ] ;;
  *) echo "usage: $0 users|t-fixed|n-fixed ..." >&2; exit 64 ;;
esac
