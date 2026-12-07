#!/bin/bash
exec /usr/bin/osascript \
  -e 'display dialog "Macteinance needs your password to finish this update." with title "Macteinance" default answer "" with hidden answer buttons {"Cancel", "OK"} default button "OK"' \
  -e 'text returned of result'
