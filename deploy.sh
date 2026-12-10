#!/bin/bash
# Tapster deploy script for macOS and Linux.
#
#   ./deploy.sh            deploy tapmath, tapster and tab to the onyx testnet
#   ./deploy.sh status     show whether each package is enabled yet
#   ./deploy.sh reporters  create 2 extra reporter keys, fund and stake them
#   ./deploy.sh cloud      create the GitHub Actions reporter keys
#   ./deploy.sh balances   show every key's GNOT balance
#   ./deploy.sh boost      top up and raise reporter stake, fund every reward pool
#   ./deploy.sh slash-demo one reporter posts a bad price and gets slashed live
#   ./deploy.sh lean       15-minute rounds for BTC, ETH and XAU to cut reporter fees
#   ./deploy.sh keeper     put the oracle's admin rights behind a 24-hour timelock
#
# It downloads gnokey (checksum-verified) into ./bin, creates or reuses a key
# named tapster-admin, rewrites the package paths to that key's namespace,
# submits the three packages in dependency order and waits for the testnet's
# approver to enable them. Nothing is sent without showing you first.
set -euo pipefail
cd "$(dirname "$0")"

VERSION="v1.8.0-rc.1"                         # the release onyx-1 runs
CHAIN_ID="${CHAIN_ID:-onyx-1}"
RPC="${RPC:-https://rpc.onyx.testnets.gno.land:443}"
GNOWEB="${GNOWEB:-https://onyx.testnets.gno.land}"
GPAS="${GPAS:-https://gpas.latest.testnets.gno.land}"
KEY="${KEY:-tapster-admin}"
GAS_FEE="${GAS_FEE:-60000ugnot}"             # 1 ugnot per 1000 gas on onyx
GAS_WANTED="${GAS_WANTED:-60000000}"
MAX_DEPOSIT="${MAX_DEPOSIT:-25000000ugnot}"   # storage deposit cap per package
ADDPKG_GAS="${ADDPKG_GAS:-120000000}"          # tapster needs ~66M; headroom
ADDPKG_FEE="${ADDPKG_FEE:-130000ugnot}"
NEED_UGNOT=40000000                           # ~40 GNOT: deploy (~12), stake+fund (10), 2 extra reporters (8), gas

bold() { printf "\033[1m%s\033[0m\n" "$*"; }
info() { printf "\033[33m▸\033[0m %s\n" "$*"; }
die()  { printf "\033[31m✗ %s\033[0m\n" "$*" >&2; exit 1; }

# ---------------------------------------------------------------------------
# gnokey
GNOKEY="$(command -v gnokey || true)"
if [ -z "$GNOKEY" ]; then
  mkdir -p bin
  GNOKEY="$PWD/bin/gnokey"
  if [ ! -x "$GNOKEY" ]; then
    os="$(uname -s | tr '[:upper:]' '[:lower:]')"; arch="$(uname -m)"
    [ "$arch" = "x86_64" ] && arch=amd64; [ "$arch" = "aarch64" ] && arch=arm64
    f="gnokey_${os}_${arch}"; base="https://github.com/gnolang/gno/releases/download/$VERSION"
    info "Downloading $f $VERSION"
    curl -fsSL -o "bin/$f" "$base/$f"; curl -fsSL -o bin/CHECKSUMS.txt "$base/CHECKSUMS.txt"
    want="$(grep " $f\$" bin/CHECKSUMS.txt | awk '{print $1}')"
    got="$(shasum -a 256 "bin/$f" 2>/dev/null | awk '{print $1}' || sha256sum "bin/$f" | awk '{print $1}')"
    [ -n "$want" ] && [ "$want" = "$got" ] || die "checksum mismatch for $f"
    mv "bin/$f" "$GNOKEY"; chmod +x "$GNOKEY"
    xattr -d com.apple.quarantine "$GNOKEY" 2>/dev/null || true
  fi
fi
info "gnokey: $GNOKEY"

# Run a gnokey transaction. With KEY_PASSWORD set the password is piped in;
# otherwise gnokey asks for it.
tx() {
  if [ -n "${KEY_PASSWORD+x}" ]; then
    # flags must come before the key name, which is the last argument
    local n=$# keyname="${!#}"
    printf '%s\n' "$KEY_PASSWORD" | "$GNOKEY" maketx "${@:1:$((n-1))}" -insecure-password-stdin "$keyname"
  else
    "$GNOKEY" maketx "$@"
  fi
}

addr_of() { "$GNOKEY" list 2>/dev/null | grep -E "\. $1 \(" | sed -E 's/.*addr: (g1[0-9a-z]+).*/\1/'; }
balance() { "$GNOKEY" query "bank/balances/$1" -remote "$RPC" 2>/dev/null | sed -nE 's/^data: "([0-9]*)ugnot"$/\1/p'; }
query()   { "$GNOKEY" query "$1" -data "$2" -remote "$RPC" 2>/dev/null | sed -n 's/^data: //p'; }
pkg_status() { query vm/qpkgmeta_json "$1" | grep -oE '"status": ?"[a-z]+"' | head -1 | sed -E 's/.*"([a-z]+)"$/\1/'; }

ensure_key() {
  local name="$1"
  if [ -z "$(addr_of "$name")" ]; then
    bold "Creating key '$name'. WRITE DOWN THE MNEMONIC it shows; it is the only backup."
    "$GNOKEY" add "$name"
  fi
  addr_of "$name"
}

ADMIN="$(ensure_key "$KEY")"
[ -n "$ADMIN" ] || die "could not read the address of key $KEY"
TAPMATH="gno.land/p/$ADMIN/tapmath/v0"
TAPSTER="gno.land/r/$ADMIN/tapster/v0"
TAB="gno.land/r/$ADMIN/tab/v0"
LASTCALL="gno.land/r/$ADMIN/lastcall/v0"

show_status() {
  for p in "$TAPMATH" "$TAPSTER" "$TAB" "$LASTCALL"; do
    s="$(pkg_status "$p")"; printf "  %-70s %s\n" "$p" "${s:-unknown}"
  done
  echo "  Approver verdicts: https://gpas.latest.testnets.gno.land/?path=<package path>"
}

# write_bot_env KEYS: point bot/.env at this realm and these reporter keys.
write_bot_env() {
  [ -f bot/.env ] || cp bot/.env.example bot/.env
  local tmp; tmp="$(mktemp)"
  grep -v -E '^(TAPSTER_REALM|REPORTER_KEYS)=|^KEY_PASSWORD=$|^GNOKEY=$' bot/.env > "$tmp" || true
  { echo "TAPSTER_REALM=$TAPSTER"; echo "REPORTER_KEYS=$1"; cat "$tmp"; } > bot/.env
  rm -f "$tmp"
}

if [ "${1:-}" = "status" ]; then show_status; exit 0; fi
if [ "${1:-}" = "balances" ]; then
  for n in "$KEY" tapster-r2 tapster-r3 cloud-r1 cloud-r2; do
    a="$(addr_of "$n")"; [ -n "$a" ] || continue
    b="$(balance "$a")"; printf "  %-14s %s  %s GNOT\n" "$n" "$a" "$(( ${b:-0} / 1000000 ))"
  done
  exit 0
fi

# ---------------------------------------------------------------------------
# Extra reporters (optional, for a livelier demo)
if [ "${1:-}" = "reporters" ]; then
  echo "Creating reporter keys. Use the SAME password as $KEY so the bot can unlock all of them."
  for n in tapster-r2 tapster-r3; do
    a="$(ensure_key "$n")"; b="$(balance "$a")"
    if [ "${b:-0}" -lt 10000000 ]; then
      info "Sending $((CLOUD_FUND/1000000)) GNOT from $KEY to $n ($a)"
      tx send -to "$a" -send "${CLOUD_FUND}ugnot" -gas-fee 20000ugnot -gas-wanted 2000000 \
        -broadcast -chainid "$CHAIN_ID" -remote "$RPC" "$KEY"
    fi
    info "Staking 2 GNOT as $n"
    tx call -pkgpath "$TAPSTER" -func Stake -args "$n" -send 2000000ugnot \
      -gas-fee "$GAS_FEE" -gas-wanted "$GAS_WANTED" -broadcast -chainid "$CHAIN_ID" -remote "$RPC" "$n"
  done
  write_bot_env "$KEY,tapster-r2,tapster-r3"
  bold "Done. The bot will report with $KEY, tapster-r2 and tapster-r3."
  echo "  Start it with:  cd bot && node reporter.mjs"
  exit 0
fi

# ---------------------------------------------------------------------------
# Boost: put real stake and real rewards behind every feed
#   ./deploy.sh boost
# Tops up the cloud reporters' fee balances, raises their stake, and funds
# the reward pools that are still empty. Amounts can be changed with
# TOPUP_TO, STAKE_TO and POOL_EACH (in GNOT).
if [ "${1:-}" = "boost" ]; then
  TOPUP_TO=$(( ${TOPUP_TO:-35} * 1000000 ))
  STAKE_TO=$(( ${STAKE_TO:-10} * 1000000 ))
  POOL_EACH=$(( ${POOL_EACH:-8} * 1000000 ))
  call() { local who="$1" send="$2"; shift 2
    printf '\n' | "$GNOKEY" maketx call -pkgpath "$TAPSTER" "$@" ${send:+-send "${send}ugnot"} \
      -gas-fee "$GAS_FEE" -gas-wanted "$GAS_WANTED" -broadcast -chainid "$CHAIN_ID" -remote "$RPC" \
      -insecure-password-stdin "$who" >/dev/null && echo "    done" || echo "    failed"; }
  bold "Admin $ADMIN has $(( $(balance "$ADMIN") / 1000000 )) GNOT"
  for n in cloud-r1 cloud-r2; do
    a="$(addr_of "$n")"; [ -n "$a" ] || { info "$n not found, skipping"; continue; }
    st="$(query vm/qeval "$TAPSTER.ReporterStake(\"$a\")" | head -1 | grep -oE '^\(-?[0-9]+' | tr -d '(')"; st="${st:-0}"
    add=$(( STAKE_TO > st ? STAKE_TO - st : 0 ))
    b="$(balance "$a")"; b="${b:-0}"; need=$(( TOPUP_TO + add - b ))
    if [ "$need" -gt 0 ]; then
      info "Sending $((need/1000000)) GNOT to $n for fees and stake"
      tx send -to "$a" -send "${need}ugnot" -gas-fee 20000ugnot -gas-wanted 2000000 \
        -broadcast -chainid "$CHAIN_ID" -remote "$RPC" "$KEY" >/dev/null && echo "    done" || echo "    failed"
    fi
    if [ "$add" -gt 0 ]; then
      info "$n stakes $((add/1000000)) more GNOT (total $((STAKE_TO/1000000)))"
      call "$n" "$add" -func Stake -args "Cloud reporter ${n#cloud-r}"
    fi
  done
  for p in BTC-USD ETH-USD XAU-USD GNOT-USD; do
    pool="$("$GNOKEY" query vm/qrender -data "$TAPSTER:json/$p" -remote "$RPC" 2>/dev/null | grep -oE '"pool": ?[0-9]+' | grep -oE '[0-9]+$')"
    if [ "${pool:-0}" -lt "$POOL_EACH" ]; then
      info "Funding the $p reward pool with $(( (POOL_EACH - ${pool:-0}) / 1000000 )) GNOT"
      tx call -pkgpath "$TAPSTER" -func Fund -args "$p" -send "$(( POOL_EACH - ${pool:-0} ))ugnot" \
        -gas-fee "$GAS_FEE" -gas-wanted "$GAS_WANTED" -broadcast -chainid "$CHAIN_ID" -remote "$RPC" "$KEY" >/dev/null && echo "    done" || echo "    failed"
    fi
  done
  echo; exec "$0" balances
fi

# ---------------------------------------------------------------------------
# Keeper: put the oracle's admin rights behind a 24-hour timelock.
#   ./deploy.sh keeper
# Publishes the Keeper realm with you as its owner, then hands it Tapster's
# admin rights. Afterwards every change is proposed on the Keeper page, waits
# 24 hours in public, and can then be executed by anyone. Only an emergency
# pause is immediate. Run `lean` before this if you want it; afterwards
# settings change only through Keeper.
if [ "${1:-}" = "keeper" ]; then
  KEEPER="gno.land/r/$ADMIN/keeper/v0"
  rm -rf dist/keeper && mkdir -p dist && cp -R gno/r/keeper dist/keeper && rm -f dist/keeper/*_test.gno
  sed -i.bak "s#gno.land/r/tapsterns/#gno.land/r/$ADMIN/#g; s#var owner address = \"OWNER_PLACEHOLDER\"#var owner address = \"$ADMIN\"#" dist/keeper/*.gno dist/keeper/gnomod.toml
  rm -f dist/keeper/*.bak
  grep -q "\"$ADMIN\"" dist/keeper/keeper.gno || die "owner address was not written"
  s="$(pkg_status "$KEEPER")"
  if [ -z "$s" ] || [ "$s" = "absent" ]; then
    bold "Publishing $KEEPER"
    tx addpkg -pkgpath "$KEEPER" -pkgdir dist/keeper -max-deposit "$MAX_DEPOSIT" \
      -gas-fee "$ADDPKG_FEE" -gas-wanted "$ADDPKG_GAS" -broadcast -chainid "$CHAIN_ID" -remote "$RPC" "$KEY" >/dev/null || die "publishing failed"
  fi
  bold "Waiting for the testnet approver to enable it…"
  for i in $(seq 1 60); do s="$(pkg_status "$KEEPER")"; printf "\r  keeper=%-8s" "${s:-?}"; [ "$s" = "live" ] && break; sleep 10; done; echo
  [ "$s" = "live" ] || die "Keeper is not live yet; run ./deploy.sh keeper again later"
  kaddr="$(query vm/qeval "$KEEPER.Address()" | grep -oE 'g1[0-9a-z]{38}' | head -1)"
  cur="$(query vm/qeval "$TAPSTER.Admin()" | grep -oE 'g1[0-9a-z]{38}' | head -1)"
  [ -n "$kaddr" ] || die "could not read the Keeper address"
  if [ "$cur" = "$kaddr" ]; then info "Keeper already holds Tapster's admin rights"
  elif [ "$cur" = "$ADMIN" ]; then
    info "Handing Tapster's admin rights to Keeper ($kaddr)"
    tx call -pkgpath "$TAPSTER" -func TransferAdmin -args "$kaddr" -gas-fee "$GAS_FEE" -gas-wanted "$GAS_WANTED" \
      -broadcast -chainid "$CHAIN_ID" -remote "$RPC" "$KEY" >/dev/null || die "transfer failed"
  else die "Tapster's admin is $cur, not you; nothing to hand over"; fi
  bold "Done. Tapster admin: $(query vm/qeval "$TAPSTER.Admin()" | grep -oE 'g1[0-9a-z]{38}' | head -1)"
  echo "  Keeper page: $GNOWEB/r/$ADMIN/keeper/v0"
  exit 0
fi

# ---------------------------------------------------------------------------
# Lean: longer rounds for BTC, ETH and XAU to cut reporter fees by about 60%.
# GNOT-USD stays at 5 minutes because Tab and Last Call lean on it.
#   ./deploy.sh lean        (LEAN_SECS=900 by default; ./deploy.sh lean 300 undoes it)
# Run it only while no Last Call game is open on those pairs: a game keeps
# the round numbering it was opened with.
if [ "${1:-}" = "lean" ]; then
  secs="${2:-${LEAN_SECS:-900}}"
  for p in BTC-USD ETH-USD XAU-USD; do
    info "$p: rounds of $((secs/60)) minutes"
    tx call -pkgpath "$TAPSTER" -func SetFeedParams -args "$p" -args "$secs" -args 2 -args 100 -args 500 -args 500 -args 2000 \
      -gas-fee "$GAS_FEE" -gas-wanted "$GAS_WANTED" -broadcast -chainid "$CHAIN_ID" -remote "$RPC" "$KEY" >/dev/null && echo "    done" || echo "    failed"
  done
  exit 0
fi

# ---------------------------------------------------------------------------
# Slash demo: one reporter posts GNOT-USD 8% too high for two rounds and is
# slashed on-chain. Run it while recording the demo video.
#   ./deploy.sh slash-demo
if [ "${1:-}" = "slash-demo" ]; then
  # A throwaway key with an empty password, so nothing has to be typed.
  n=fat-finger-fred
  if [ -z "$(addr_of "$n")" ]; then
    m="$("$GNOKEY" generate 2>/dev/null | tail -1)"
    printf '%s\n\n' "$m" | "$GNOKEY" add "$n" --recover --insecure-password-stdin >/dev/null 2>&1 || die "could not create $n"
  fi
  a="$(addr_of "$n")"; b="$(balance "$a")"
  if [ "${b:-0}" -lt 3000000 ]; then
    info "Sending 4 GNOT from $KEY to $n"
    tx send -to "$a" -send 4000000ugnot -gas-fee 20000ugnot -gas-wanted 2000000 \
      -broadcast -chainid "$CHAIN_ID" -remote "$RPC" "$KEY" >/dev/null
  fi
  st="$(query vm/qeval "$TAPSTER.ReporterStake(\"$a\")" | head -1)"
  if echo "$st" | grep -q "(0 int64)"; then
    info "Staking 2 GNOT as 'Fat-finger Fred'"
    printf '\n' | "$GNOKEY" maketx call -pkgpath "$TAPSTER" -func Stake -args "Fat-finger Fred" -send 2000000ugnot \
      -gas-fee "$GAS_FEE" -gas-wanted "$GAS_WANTED" -broadcast -chainid "$CHAIN_ID" -remote "$RPC" \
      -insecure-password-stdin "$n" >/dev/null
  fi
  bold "Fat-finger Fred now reports GNOT-USD 8% high for about 12 minutes."
  echo "  Watch it get slashed: https://tapster-gno.vercel.app/#feeds  (Last round panel)"
  echo "  and on-chain:         $GNOWEB/r/$ADMIN/tapster/v0:activity"
  cd bot && REPORTER_KEYS="$n" KEY_PASSWORD="" CHAOS_KEY="$n" CHAOS_BPS=800 PAIRS=GNOT-USD RUN_MINUTES=12 node reporter.mjs
  exit 0
fi

# ---------------------------------------------------------------------------
# Cloud reporters: run the bot on GitHub Actions instead of this computer
if [ "${1:-}" = "cloud" ]; then
  [ "$(pkg_status "$TAPSTER")" = "live" ] || die "$TAPSTER is not live yet"
  phrases=""
  CLOUD_FUND="${CLOUD_FUND:-50000000}"  # 50 GNOT each, about 3 days of reporting
  for i in 1 2; do
    n="cloud-r$i"
    if [ -z "$(addr_of "$n")" ]; then
      m="$("$GNOKEY" generate 2>/dev/null | tail -1)"
      [ "$(echo "$m" | wc -w | tr -d ' ')" = "24" ] || die "could not generate a recovery phrase"
      printf '%s\n\n' "$m" | "$GNOKEY" add "$n" --recover --insecure-password-stdin >/dev/null 2>&1 || die "could not create $n"
      echo "$m" > ".cloud-r$i.phrase"
    fi
    [ -f ".cloud-r$i.phrase" ] || die "$n exists but .cloud-r$i.phrase is missing; delete the key with: $GNOKEY delete $n"
    a="$(addr_of "$n")"; b="$(balance "$a")"
    if [ "${b:-0}" -lt 10000000 ]; then
      info "Sending $((CLOUD_FUND/1000000)) GNOT from $KEY to $n ($a)"
      tx send -to "$a" -send "${CLOUD_FUND}ugnot" -gas-fee 20000ugnot -gas-wanted 2000000 \
        -broadcast -chainid "$CHAIN_ID" -remote "$RPC" "$KEY"
    fi
    st="$(query vm/qeval "$TAPSTER.ReporterStake(\"$a\")" | head -1)"
    if echo "$st" | grep -q "(0 int64)"; then
      info "Staking 2 GNOT as $n"
      printf '\n' | "$GNOKEY" maketx call -pkgpath "$TAPSTER" -func Stake -args "Cloud reporter $i" -send 2000000ugnot \
        -gas-fee "$GAS_FEE" -gas-wanted "$GAS_WANTED" -broadcast -chainid "$CHAIN_ID" -remote "$RPC" \
        -insecure-password-stdin "$n"
    fi
    phrases="$phrases${phrases:+|}$(cat ".cloud-r$i.phrase")"
  done
  printf '%s' "$phrases" > .cloud-secret.txt
  (command -v pbcopy >/dev/null && pbcopy < .cloud-secret.txt && copied=1) || copied=0
  bold "Cloud reporters are funded and staked."
  echo
  echo "Last step, in your browser:"
  echo "  1. Open https://github.com/Onegeex/tapster/settings/secrets/actions/new"
  echo "  2. Name:  REPORTER_MNEMONICS"
  if [ "$copied" = "1" ]; then
    echo "  3. Value: press Cmd+V (it is already on your clipboard), then click Add secret"
  else
    echo "  3. Value: paste the contents of the file .cloud-secret.txt, then click Add secret"
  fi
  echo "  4. Open https://github.com/Onegeex/tapster/actions , pick 'Tapster reporter', click 'Run workflow'"
  echo
  echo "After that the bot runs on GitHub around the clock; you can stop it on this computer."
  echo
  echo "Each cloud reporter spends about 25 GNOT a day on fees (about half after ./deploy.sh lean). Top them up from https://faucet.gno.land:"
  for i in 1 2; do echo "  cloud-r$i: $(addr_of "cloud-r$i")"; done
  echo "Check their balances any time with: ./deploy.sh balances"
  exit 0
fi

# ---------------------------------------------------------------------------
# Funds
bold "Deployer: $ADMIN"
bal="$(balance "$ADMIN")"; bal="${bal:-0}"
while [ "$bal" -lt "$NEED_UGNOT" ]; do
  info "Balance $((bal/1000000)) GNOT. Need about $((NEED_UGNOT/1000000)) GNOT on $CHAIN_ID."
  info "Open https://faucet.gno.land, choose the current testnet, paste $ADMIN and request (repeat if needed)."
  (command -v open >/dev/null && open "https://faucet.gno.land") || true
  read -r -p "Press Enter after requesting from the faucet (or type 'skip' to continue anyway): " ans
  [ "$ans" = "skip" ] && break
  bal="$(balance "$ADMIN")"; bal="${bal:-0}"
done

# ---------------------------------------------------------------------------
# Build: rewrite namespace and admin
rm -rf dist && mkdir -p dist
cp -R gno/p/tapmath dist/tapmath; cp -R gno/r/tapster dist/tapster; cp -R gno/r/tab dist/tab; cp -R gno/r/lastcall dist/lastcall
find dist -type f \( -name '*.gno' -o -name 'gnomod.toml' \) -print0 | xargs -0 sed -i.bak "s#gno.land/p/tapsterns/#gno.land/p/$ADMIN/#g; s#gno.land/r/tapsterns/#gno.land/r/$ADMIN/#g"
sed -i.bak "s#var admin address = \"ADMIN_PLACEHOLDER\"#var admin address = \"$ADMIN\"#" dist/tapster/tapster.gno
find dist -name '*.bak' -delete
# Tests live in the repo; leaving them out of the upload keeps the package's
# typecheck and enable gas well under the testnet approver's limit.
find dist -name '*_test.gno' -delete
grep -q "\"$ADMIN\"" dist/tapster/tapster.gno || die "admin address was not written"
cp web/index.html dist/index.html; printf "window.TAPSTER_CONFIG = { ns: \"%s\" };\n" "$ADMIN" > dist/config.js

# ---------------------------------------------------------------------------
# Submit
deploy() {
  local dir="$1" path="$2" s
  s="$(pkg_status "$path")"
  if [ -n "$s" ] && [ "$s" != "absent" ]; then info "$path is already on chain ($s), skipping"; return; fi
  bold "Submitting $path"
  tx addpkg -pkgpath "$path" -pkgdir "$dir" -max-deposit "$MAX_DEPOSIT" \
    -gas-fee "$ADDPKG_FEE" -gas-wanted "$ADDPKG_GAS" -broadcast -chainid "$CHAIN_ID" -remote "$RPC" "$KEY"
}
deploy dist/tapmath "$TAPMATH"
deploy dist/tapster "$TAPSTER"
deploy dist/tab "$TAB"
deploy dist/lastcall "$LASTCALL"

bold "Waiting for the testnet approver to enable the packages (usually seconds to minutes)…"
for i in $(seq 1 60); do
  a="$(pkg_status "$TAPMATH")"; b="$(pkg_status "$TAPSTER")"; c="$(pkg_status "$TAB")"; d="$(pkg_status "$LASTCALL")"
  printf "\r  tapmath=%-8s tapster=%-8s tab=%-8s lastcall=%-8s" "${a:-?}" "${b:-?}" "${c:-?}" "${d:-?}"
  [ "$a" = "live" ] && [ "$b" = "live" ] && [ "$c" = "live" ] && [ "$d" = "live" ] && break
  sleep 10
done
echo
show_status

# ---------------------------------------------------------------------------
# Become the first reporter and seed the reward pool
if [ "$(pkg_status "$TAPSTER")" = "live" ]; then
  stake="$(query vm/qeval "$TAPSTER.ReporterStake(\"$ADMIN\")" | head -1)"
  if echo "$stake" | grep -q "(0 int64)"; then
    info "Staking 5 GNOT as reporter 'Tapster Genesis'"
    tx call -pkgpath "$TAPSTER" -func Stake -args "Tapster Genesis" -send 5000000ugnot \
      -gas-fee "$GAS_FEE" -gas-wanted "$GAS_WANTED" -broadcast -chainid "$CHAIN_ID" -remote "$RPC" "$KEY"
    info "Funding the GNOT-USD reward pool with 5 GNOT"
    tx call -pkgpath "$TAPSTER" -func Fund -args "GNOT-USD" -send 5000000ugnot \
      -gas-fee "$GAS_FEE" -gas-wanted "$GAS_WANTED" -broadcast -chainid "$CHAIN_ID" -remote "$RPC" "$KEY"
  fi
fi

grep -q "^REPORTER_KEYS=.*tapster-r2" bot/.env 2>/dev/null || write_bot_env "$KEY"

bold "Done."
echo "  Oracle:   $GNOWEB/r/$ADMIN/tapster/v0"
echo "  Tab demo: $GNOWEB/r/$ADMIN/tab/v0"
echo "  Last Call: $GNOWEB/r/$ADMIN/lastcall/v0"
echo "  Web app:  dist/index.html (or any host with ?ns=$ADMIN)"
echo "  Next:     ./deploy.sh reporters   then   cd bot && node reporter.mjs"
