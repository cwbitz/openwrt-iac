-- Per-host Snort3 IDS configuration (the project converges this file).
-- Passive IDS on br-lan; edit HOME_NET/rules as needed.
HOME_NET = '10.0.0.0/8'
EXTERNAL_NET = '!$HOME_NET'

include '/etc/snort/snort_defaults.lua'

perf_monitor = {
  base = true,
  cpu = true,
  flow = true,
  seconds = 60,
  output = 'file',
  format = 'csv',
  max_file_size = 52428800,
}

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
    timestamp seconds
    pkt_num pkt_gen pkt_len
    iface
    proto
    dir
    src_addr src_port
    dst_addr dst_port
    gid sid rev
    action
    class priority service
    msg
  ]],
}

alert_syslog = {
  level = 'info',
}
