#!/usr/bin/env bash
export PATH="$PATH:$HOME/.foundry/bin"
cd /mnt/d/"RITUAL BUNTY" || exit 1

echo "=== gas price (wei) ==="
GP=$(cast gas-price --rpc-url https://rpc.ritualfoundation.org)
echo "$GP"

echo "=== deploy gas estimate ==="
BYTECODE=$(cat out/BountyJudge.sol/BountyJudge.json | python3 -c 'import sys,json;print(json.load(sys.stdin)["bytecode"]["object"])')
GAS=$(cast estimate --rpc-url https://rpc.ritualfoundation.org --create "$BYTECODE")
echo "$GAS"

echo "=== total cost (RITUAL) ==="
python3 -c "gp=$GP; gas=$GAS; print(f'{gp*gas/1e18:.8f} RITUAL  ({gas} gas x {gp} wei)')"
