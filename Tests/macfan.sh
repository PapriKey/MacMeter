#!/bin/bash
# Never use admin rights or real IOKit during this integration test.
set -euo pipefail
cd "$(dirname "$0")/.."
test "$(id -u)" != 0
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cp Tools/macfan/{Cargo.toml,Cargo.lock} "$tmp/"
mkdir "$tmp/src"
sed -e 's@/var/run/com.healer.macmeter.macfan.lock@./backend.lock@' \
    -e 's@/private/tmp/macmeter-@./mock-@' \
    -e 's/if !macfan::smc::is_root() || unsafe { getuid() } != 0/if macfan::smc::is_root() || unsafe { getuid() } == 0/' \
    Tools/macfan/src/main.rs > "$tmp/src/main.rs"
clang -c Tests/macfan_mock.c -o "$tmp/mock.o"
cp Tests/macfan_mock.py "$tmp/"
cd "$tmp"
cargo rustc --locked --target-dir "$tmp/target" -- -C "link-arg=$tmp/mock.o"
nm -u target/debug/macmeter-macfan > undefined
if grep -E '_IO(Service|Connect|Object)' undefined; then exit 1; fi
python3 macfan_mock.py
