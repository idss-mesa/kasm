#!/bin/bash
# oubliette-notice — the start-of-session notice. Started once per desktop
# session from /etc/xdg/autostart/oubliette-notice.desktop.
. /etc/oubliette/release 2>/dev/null
agent=
[ "${OUB_VARIANT:-}" = agent ] && agent=$'\n  •  tool calls the AI agents make are recorded; they use a model on this machine only'
exec zenity --info --no-wrap --title="KASM Ubuntu Oubliette — monitored session" --ok-label="I understand" --text="\
<b>This is a monitored session for protected data.</b>

Signed in as <b>${IPLANT_USER:-unknown}</b> (execution ${IPLANT_EXECUTION_ID:-unknown}).

  •  the screen is watermarked with your CyVerse username and the time
  •  the commands you run and your viewer connections are recorded${agent}
  •  clipboard, file upload and download, printing and audio are switched off
  •  there is no browser, mail or chat client, and no sudo
  •  the session resets after $(( ${OUB_MAX_SESSION:-28800} / 3600 )) hours; the viewer disconnects after 15 minutes without input

Keep protected data inside this session and the Data Store collections approved for it.
Run <tt>oubliette-check</tt> in a terminal to see the policy in force."
