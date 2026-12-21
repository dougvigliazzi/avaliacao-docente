#!/usr/bin/env bash
#
# php8-migrate.sh - mechanical PHP 4/5 -> PHP 8 migration helper.
#
# DRY-RUN BY DEFAULT: shows what would change and writes nothing.
# Use --apply to modify files.
#
# What it rewrites automatically
#   1. Short open tags   <? / <?echo   ->  <?php          (xml decls and <?= untouched)
#   2. mysql_* calls     -> kept as-is, but a generated mysql_compat.php shim
#                           (mysqli-backed) is require_once'd in every file that uses them
#   3. $HTTP_*_VARS      -> $_GET / $_POST / $_COOKIE / $_SERVER / $_SESSION / $_ENV / $_FILES
#   4. session_register("x") -> $_SESSION['x'] = $x ?? null
#   5. get_magic_quotes_gpc() -> false
#   6. (opt-in) --register-globals-shim: emulate register_globals (INSECURE stopgap)
#
# What it only REPORTS (needs a human): each(), ereg*/split(), create_function(),
#   session_is_registered/unregister, money_format(), $str{0} offsets, is_resource()
#   on mysql results, $_SESSION without session_start(), unsupported mysql_* funcs,
#   and how many queries are built by string concatenation (SQL-injection risk).
#
# Usage: tools/php8-migrate.sh [--apply] [--register-globals-shim] [--no-git-check] [DIR]
#
# Needs: bash, perl, grep, find, cmp. Optional: php (for `php -l` syntax check).
# Files are processed byte-for-byte (encoding and CRLF/LF preserved).

set -euo pipefail

APPLY=0
RG_SHIM=0
GIT_CHECK=1
ROOT="."

while (($#)); do
  case "$1" in
    --apply) APPLY=1 ;;
    --register-globals-shim) RG_SHIM=1 ;;
    --no-git-check) GIT_CHECK=0 ;;
    -h|--help) sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "Unknown option: $1" >&2; exit 2 ;;
    *) ROOT="$1" ;;
  esac
  shift
done

command -v perl >/dev/null || { echo "perl is required" >&2; exit 1; }
[[ -d "$ROOT" ]] || { echo "Not a directory: $ROOT" >&2; exit 1; }
ROOT="$(cd "$ROOT" && pwd)"

# ---------------------------------------------------------------- git safety
if ((APPLY && GIT_CHECK)); then
  if ! git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    echo "Not a git repo. Re-run with --no-git-check if you really want to proceed." >&2
    exit 1
  fi
  if [[ -n "$(git -C "$ROOT" status --porcelain)" ]]; then
    echo "Working tree is not clean. Commit or stash first so the migration diff is reviewable." >&2
    exit 1
  fi
  branch="$(git -C "$ROOT" rev-parse --abbrev-ref HEAD)"
  if [[ "$branch" == "master" || "$branch" == "main" ]]; then
    echo "On '$branch' - creating branch php8-migration (never migrating on the main branch)."
    git -C "$ROOT" checkout -b php8-migration
  fi
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
: > "$TMP/manual"
: > "$TMP/lintfail"

# ------------------------------------------------------- perl transformation
cat > "$TMP/t.pl" <<'PERL'
use strict; use warnings;
binmode STDIN; binmode STDOUT;
local $/;
my $s = <STDIN>;
$s = '' unless defined $s;
my $mysql_rel = $ENV{SHIM_REL} // '';
my $rg_rel    = $ENV{RG_REL}   // '';
my %c;

# 1. short open tags
$c{short_tags}  = ($s =~ s/<\?(?=\s|\z)/<?php/g) || 0;
$c{short_tags} += ($s =~ s/<\?(?=[A-Za-z\$])(?!(?i:php)\b|xml\b)/<?php /g) || 0;

# 3. $HTTP_*_VARS
$c{http_vars}  = ($s =~ s/\$HTTP_(GET|POST|COOKIE|SERVER|SESSION|ENV)_VARS\b/\$_$1/g) || 0;
$c{http_vars} += ($s =~ s/\$HTTP_POST_FILES\b/\$_FILES/g) || 0;

# 4. session_register("name") with a literal name
$c{session_register} =
  ($s =~ s/\bsession_register\s*\(\s*(["'])(\w+)\1\s*\)/\$_SESSION['$2'] = \$$2 ?? null/g) || 0;

# 5. magic quotes were removed in PHP 5.4 / 8
$c{magic_quotes} = ($s =~ s/\bget_magic_quotes_gpc\s*\(\s*\)/false/g) || 0;

# 2. mysql_* shim include (after the first open tag)
my $calls = () = $s =~ /\bmysql_[a-z_]+\s*\(/g;
if ($calls && $s !~ /mysql_compat\.php/ && $mysql_rel ne '') {
  $c{mysql_shim} = $calls if $s =~ s/<\?php/<?php require_once $mysql_rel;/i;
}

# 6. register_globals shim (opt-in)
if ($rg_rel ne '' && $s !~ /register_globals_compat\.php/) {
  $c{rg_shim} = 1 if $s =~ s/<\?php/<?php require_once $rg_rel;/i;
}

print $s;
if (my $st = $ENV{STATS_FILE}) {
  open my $fh, '>', $st or die;
  print $fh join(' ', map { "$_=$c{$_}" } grep { $c{$_} } sort keys %c);
  close $fh;
}
PERL

# ------------------------------------------------- review-only scan patterns
SCAN_LABEL=(
  "each() removed in PHP 8 - rewrite with foreach"
  "ereg*/split* removed - use preg_*"
  "create_function() removed - use closures"
  "session_is_registered/unregister removed - use \$_SESSION"
  "session_register with non-literal argument - fix by hand"
  "money_format() removed - use NumberFormatter"
  "\$str{n} curly offset removed - use \$str[n]"
  "is_resource() on mysql result - mysqli returns an object"
  "mysql_* function not covered by the shim"
)
SCAN_RE=(
  '\beach\s*\('
  '\b(ereg|eregi|ereg_replace|eregi_replace|split|spliti)\s*\('
  '\bcreate_function\s*\('
  '\bsession_(is_registered|unregister)\s*\('
  '\bsession_register\s*\('
  '\bmoney_format\s*\('
  '\$[A-Za-z_][A-Za-z0-9_]*\{'
  '\bis_resource\s*\('
  '\bmysql_(db_query|list_[a-z]+|fetch_field|field_[a-z]+|tablename|pconnect|ping|stat|thread_id|get_[a-z_]+|info|unbuffered_query|result_[a-z]+)\s*\('
)

scan() {
  local f="$1" rel="$2" i
  for i in "${!SCAN_RE[@]}"; do
    grep -nE "${SCAN_RE[$i]}" "$f" 2>/dev/null | while IFS= read -r line; do
      printf '%s:%s  [%s]\n' "$rel" "${line%%:*}" "${SCAN_LABEL[$i]}" >> "$TMP/manual"
    done || true
  done
  if grep -q '\$_SESSION' "$f" && ! grep -qE '\bsession_start\s*\(' "$f"; then
    printf '%s  [uses $_SESSION but never calls session_start() - make sure an include does]\n' "$rel" >> "$TMP/manual"
  fi
}

# -------------------------------------------------------------------- main
mode="DRY-RUN (nothing will be written; use --apply)"
((APPLY)) && mode="APPLY"
echo "php8-migrate: $mode"
echo "root: $ROOT"
echo

HAVE_PHP=0
command -v php >/dev/null 2>&1 && HAVE_PHP=1

total=0; changed=0; inject=0
while IFS= read -r -d '' f; do
  total=$((total + 1))
  rel="${f#"$ROOT"/}"
  d="$(dirname "$rel")"
  up=""
  if [[ "$d" != "." ]]; then
    IFS=/ read -ra parts <<<"$d"
    for _ in "${parts[@]}"; do up+="/.."; done
  fi
  export SHIM_REL="__DIR__ . '${up}/mysql_compat.php'"
  if ((RG_SHIM)); then export RG_REL="__DIR__ . '${up}/register_globals_compat.php'"; else export RG_REL=""; fi
  export STATS_FILE="$TMP/stats"
  : > "$STATS_FILE"

  perl "$TMP/t.pl" < "$f" > "$TMP/out"

  if ! cmp -s "$f" "$TMP/out"; then
    changed=$((changed + 1))
    printf '  %-38s %s\n' "$rel" "$(cat "$STATS_FILE")"
  fi

  scan "$TMP/out" "$rel"
  inject=$((inject + $(grep -cE '\b(mysql|mysqli)_query\s*\(.*\$' "$TMP/out" || true)))

  if ((HAVE_PHP)) && ! php -l "$TMP/out" >/dev/null 2>&1; then
    echo "$rel" >> "$TMP/lintfail"
  fi

  if ((APPLY)) && ! cmp -s "$f" "$TMP/out"; then
    cat "$TMP/out" > "$f"      # preserves mode/ownership
  fi
done < <(find "$ROOT" -type f \( -name '*.php' -o -name '*.inc' -o -name '*.phtml' \) \
           -not -path '*/.git/*' -not -path '*/vendor/*' -not -path '*/node_modules/*' \
           -not -name 'mysql_compat.php' -not -name 'register_globals_compat.php' -print0 | sort -z)

# --------------------------------------------------------- generated shims
write_shims() {
  cat > "$ROOT/mysql_compat.php" <<'PHP'
<?php
/**
 * mysql_* -> mysqli compatibility layer (generated by php8-migrate.sh).
 * TEMPORARY: lets legacy code run on PHP 7/8. Migrate callers to mysqli or PDO
 * with prepared statements, then delete this file.
 */
if (!function_exists('mysql_connect')) {
    mysqli_report(MYSQLI_REPORT_OFF); // keep legacy "returns false" behaviour (PHP 8.1 throws by default)
    $GLOBALS['__mysql_compat_link'] = null;

    function __mysql_compat_link($l = null) { return $l ? $l : $GLOBALS['__mysql_compat_link']; }

    function mysql_connect($host = null, $user = null, $pass = null) {
        $port = null;
        if (is_string($host) && strpos($host, ':') !== false && $host[0] !== '/') {
            list($host, $port) = explode(':', $host, 2);
            $port = (int)$port;
        }
        $l = $port ? @mysqli_connect($host, $user, $pass, '', $port) : @mysqli_connect($host, $user, $pass);
        if ($l) { $GLOBALS['__mysql_compat_link'] = $l; }
        return $l;
    }
    function mysql_pconnect($h = null, $u = null, $p = null) { return mysql_connect('p:' . $h, $u, $p); }
    function mysql_select_db($db, $l = null)      { return mysqli_select_db(__mysql_compat_link($l), $db); }
    function mysql_set_charset($cs, $l = null)    { return mysqli_set_charset(__mysql_compat_link($l), $cs); }
    function mysql_query($q, $l = null)           { return mysqli_query(__mysql_compat_link($l), $q); }
    function mysql_unbuffered_query($q, $l = null){ return mysqli_query(__mysql_compat_link($l), $q, MYSQLI_USE_RESULT); }
    function mysql_error($l = null) {
        $l = __mysql_compat_link($l);
        return $l ? mysqli_error($l) : (string)mysqli_connect_error();
    }
    function mysql_errno($l = null) {
        $l = __mysql_compat_link($l);
        return $l ? mysqli_errno($l) : (int)mysqli_connect_errno();
    }
    function mysql_close($l = null)               { $l = __mysql_compat_link($l); return $l ? mysqli_close($l) : false; }
    function mysql_real_escape_string($s, $l = null) { return mysqli_real_escape_string(__mysql_compat_link($l), (string)$s); }
    function mysql_escape_string($s)              { return mysqli_real_escape_string(__mysql_compat_link(), (string)$s); }
    function mysql_affected_rows($l = null)       { return mysqli_affected_rows(__mysql_compat_link($l)); }
    function mysql_insert_id($l = null)           { return mysqli_insert_id(__mysql_compat_link($l)); }
    function mysql_num_rows($r)                   { return mysqli_num_rows($r); }
    function mysql_num_fields($r)                 { return mysqli_num_fields($r); }
    function mysql_free_result($r)                { mysqli_free_result($r); return true; }
    function mysql_data_seek($r, $n)              { return mysqli_data_seek($r, $n); }
    function mysql_fetch_array($r, $t = MYSQLI_BOTH) { $x = mysqli_fetch_array($r, $t); return $x === null ? false : $x; }
    function mysql_fetch_assoc($r)                { $x = mysqli_fetch_assoc($r); return $x === null ? false : $x; }
    function mysql_fetch_row($r)                  { $x = mysqli_fetch_row($r);   return $x === null ? false : $x; }
    function mysql_fetch_object($r, $c = 'stdClass', $p = array()) {
        $x = mysqli_fetch_object($r, $c, $p); return $x === null ? false : $x;
    }
    function mysql_result($r, $row, $field = 0) {
        if (!mysqli_data_seek($r, $row)) { return false; }
        $x = mysqli_fetch_array($r, MYSQLI_BOTH);
        return ($x === null || !array_key_exists($field, $x)) ? false : $x[$field];
    }
}
PHP

  if ((RG_SHIM)); then
    cat > "$ROOT/register_globals_compat.php" <<'PHP'
<?php
/**
 * register_globals emulation (generated by php8-migrate.sh).
 * !!! INSECURE STOPGAP !!! Any request parameter can overwrite any global variable.
 * Use only to get the legacy app running, then replace each use with
 * $_GET / $_POST / $_REQUEST lookups and delete this file.
 */
if (!defined('REGISTER_GLOBALS_COMPAT')) {
    define('REGISTER_GLOBALS_COMPAT', 1);
    $__rg_reserved = array('GLOBALS','_GET','_POST','_COOKIE','_FILES','_SERVER','_ENV','_REQUEST','_SESSION');
    foreach (array($_GET, $_POST, $_COOKIE) as $__rg_src) {   // old EGPCS order: later wins
        foreach ($__rg_src as $__rg_k => $__rg_v) {
            if (is_string($__rg_k) && preg_match('/^[A-Za-z_][A-Za-z0-9_]*$/', $__rg_k)
                && !in_array($__rg_k, $__rg_reserved, true)) {
                $GLOBALS[$__rg_k] = $__rg_v;
            }
        }
    }
    unset($__rg_reserved, $__rg_src, $__rg_k, $__rg_v);
}
PHP
  fi
}

if ((APPLY)); then
  write_shims
  echo
  echo "Wrote: mysql_compat.php$( ((RG_SHIM)) && echo ', register_globals_compat.php')"
fi

# ----------------------------------------------------------------- summary
echo
echo "== Summary =="
echo "files scanned : $total"
echo "files changed : $changed"
echo "queries built with variables (injection risk, fix with prepared statements): $inject"

if ((HAVE_PHP)); then
  if [[ -s "$TMP/lintfail" ]]; then
    echo
    echo "== php -l syntax errors (after transform) =="
    cat "$TMP/lintfail"
  else
    echo "php -l        : all files OK"
  fi
else
  echo "php -l        : skipped (php not installed). Run 'php -l' on each file once PHP 8 is available."
fi

if [[ -s "$TMP/manual" ]]; then
  echo
  echo "== Needs manual review ($(wc -l < "$TMP/manual") items) =="
  sort -u "$TMP/manual"
fi

echo
if ((APPLY)); then
  echo "Next: review 'git diff', test login/vote/results flows on PHP 8, then commit on the migration branch."
else
  echo "Dry-run only. Re-run with --apply to write changes."
fi
