#!/bin/bash
# GRIME AI landing-screen panel (appended to /etc/motd)
v=$(/opt/grimeai/bin/python -c "from importlib.metadata import version; print(version('grime-ai'))" 2>/dev/null || echo '?')
printf '\n  \033[1mGRIME-AI %s\033[0m  —  Applications > Science > GRIME-AI, or run: grime-ai   (SAGE: grime-ai-sage)\n' "$v"
printf '  Settings and outputs: ~/Documents/GRIME-AI  ·  save results to ~/data-store to keep them\n'
printf '  conda env: /opt/grimeai  (micromamba run -p /opt/grimeai python ...)\n\n'
