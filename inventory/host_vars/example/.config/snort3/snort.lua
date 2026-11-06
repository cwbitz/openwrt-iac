-- Per-host Snort3 IDS configuration (operator-owned; seeded once).
-- Passive IDS on br-lan; edit HOME_NET/rules as needed.
include '/etc/snort/snort_defaults.lua'

HOME_NET = '10.0.0.0/8'
EXTERNAL_NET = '!$HOME_NET'

daq = {
  module = 'afpacket',
  inputs = { 'br-lan' },
}

ips = {
  include = '/etc/snort/rules/snort3.rules',
  variables = {
    nets = {
      HOME_NET = HOME_NET,
      EXTERNAL_NET = EXTERNAL_NET,
    },
  },
}
