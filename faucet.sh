#!/usr/bin/env bash
ADDR="0x043DD4cf4300C4ea2B4898A11ca339D57315B5c7"
echo "=== faucet info ==="
curl -s https://faucet.ritualfoundation.org/api/info
echo ""
echo "=== claim ==="
curl -s -X POST https://faucet.ritualfoundation.org/api/claim \
  -H "Content-Type: application/json" \
  -d "{\"address\": \"$ADDR\"}"
echo ""
