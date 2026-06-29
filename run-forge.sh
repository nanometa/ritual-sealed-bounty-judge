#!/usr/bin/env bash
export PATH="$PATH:$HOME/.foundry/bin"
cd /mnt/d/"RITUAL BUNTY" || exit 1
forge "$@"
