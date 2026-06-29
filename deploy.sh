#!/usr/bin/env bash
# Deploy BountyJudge to Ritual Chain (chain 1979).
# Run: wsl -e bash /mnt/d/"RITUAL BUNTY"/deploy.sh
export PATH="$PATH:$HOME/.foundry/bin"
cd /mnt/d/"RITUAL BUNTY" || exit 1
set -a
source .env
set +a

echo "=== Deployer balance ==="
cast balance "0x043DD4cf4300C4ea2B4898A11ca339D57315B5c7" --rpc-url "$RITUAL_RPC_URL"

echo "=== Deploying BountyJudge ==="
forge script script/Deploy.s.sol:DeployScript \
  --rpc-url "$RITUAL_RPC_URL" \
  --broadcast \
  -vvvv
