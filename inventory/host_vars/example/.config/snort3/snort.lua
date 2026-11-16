-- Per-host Snort3 IDS configuration (operator-owned; seeded once).
-- Passive IDS on br-lan; edit HOME_NET/rules as needed.
HOME_NET = '10.0.0.0/8'
EXTERNAL_NET = '!$HOME_NET'

include '/etc/snort/snort_defaults.lua'

daq = {
  module_dirs = { '/usr/lib/daq/' },
  inputs = { 'br-lan' },
  modules = {
    { name = 'afpacket', mode = 'passive', variables = {} },
  },
}

ips = {
  include = '/etc/snort/rules/snort3.rules',
  variables = default_variables,
}

output = {
  logdir = '/var/log',
  show_year = true,
}

alert_json = {
  file = true,
  fields = [[
    timestamp
    pkt_num pkt_gen pkt_len
    proto
    dir
    src_addr src_port
    dst_addr dst_port
    gid sid rev
    action
    msg
  ]],
}

alert_syslog = {
  level = 'info',
}
