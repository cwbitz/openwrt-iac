"""Regression coverage for the fixes found during the live-device test run."""
from __future__ import annotations

import pathlib

ROOT = pathlib.Path(__file__).resolve().parents[1]


def read(relative: str) -> str:
    return (ROOT / relative).read_text(encoding="utf-8")


def role_index(playbook: str, role: str) -> int:
    lines = read(playbook).splitlines()
    for index, line in enumerate(lines):
        if line.strip() == f"- role: {role}":
            return index
    raise AssertionError(f"{playbook} does not declare role {role}")


def test_usteer_template_is_uci() -> None:
    first = read("roles/usteer/templates/usteer.j2").splitlines()[0]
    assert first == "config usteer"


def test_python_playbooks_probe_credentials() -> None:
    for playbook in ("playbooks/python_bootstrap.yml", "playbooks/python_remove.yml"):
        assert "import_playbook: connectivity_probe.yml" in read(playbook)


def test_adguardhome_runs_before_dhcp() -> None:
    playbook = "playbooks/openwrt.yml"
    assert role_index(playbook, "adguardhome") < role_index(playbook, "dhcp")


def test_network_preflight_stages_the_probe_in_check_mode() -> None:
    blocks = read("roles/network/tasks/preflight.yml").split("- name:")
    install = next(block for block in blocks if "install the topology probe" in block)
    assert "check_mode: false" in install


def test_dhcp_requires_an_upstream_when_agh_and_honk_are_off() -> None:
    assert "dhcp.dnsmasq.server" in read("roles/dhcp/tasks/main.yml")
    assert "dhcp_dnsmasq_upstreams" in read("roles/dhcp/templates/dhcp.j2")


def test_project_owned_configs_discard_uci_deltas() -> None:
    for task_file, package in (
        ("roles/network/tasks/apply.yml", "network"),
        ("roles/dhcp/tasks/main.yml", "dhcp"),
        ("roles/firewall/tasks/main.yml", "firewall"),
    ):
        assert f"uci, revert, {package}" in read(task_file)


def test_network_guard_applies_only_the_selected_host() -> None:
    playbook = read("playbooks/openwrt.yml")
    assert "hosts: \"{{ target_host | default('openwrt') }}\"" in playbook
    probe = read("playbooks/connectivity_probe.yml")
    assert "{{ [target_host] if (target_host | default('', true)" in probe
    guard = read("playbooks/network_guarded.yml")
    assert "'network' in ansible_run_tags and 'all' not in ansible_run_tags" in guard


def test_network_guard_creates_the_helper_directory() -> None:
    playbook = read("playbooks/network_guarded.yml")
    assert playbook.index("path: /usr/lib/openwrt-iac") < playbook.index("network-guard.sh")


def test_firewall_template_avoids_fw3_only_options() -> None:
    template = read("roles/firewall/templates/firewall.j2")
    assert "custom_chains" not in template
    assert "disable_ipv6" not in template


def test_network_rebinds_dropbear_after_a_restart() -> None:
    helper = ROOT / "roles/network/files/dropbear-rebind.sh"
    assert helper.is_file()
    assert helper.stat().st_mode & 0o111
    tasks = read("roles/network/tasks/apply.yml")
    assert "dropbear-rebind.sh" in tasks
    assert "delay: 25" in tasks
    blocks = tasks.split("- name:")
    wait = next(block for block in blocks if "Wait for the management connection" in block)
    assert "failed_when: false" not in wait
    assert "ignore_errors: true" in wait


def test_hostkeys_retries_transient_key_scans() -> None:
    makefile = read("Makefile")
    block = makefile.split("hostkeys: vault-init", 1)[1].split("\n\n", 1)[0]
    assert "for attempt in 1 2 3 4 5" in block
    assert "sleep 2" in block
    assert "awk" in block


def test_network_restart_runs_detached_and_records_its_status() -> None:
    tasks = read("roles/network/tasks/apply.yml")
    blocks = tasks.split("- name:")
    restart = next(block for block in blocks if "Restart the network with the new configuration" in block)
    assert "async: 10" in restart
    assert "poll: 0" in restart
    assert "setsid sh -c" in restart
    assert "/tmp/openwrt-network-restart.rc" in restart
    assert "openwrt_network_restart_status" in tasks


def test_wireless_payload_is_sent_over_stdin() -> None:
    task = read("roles/wireless/tasks/main.yml")
    assert "environment:" not in task
    assert "stdin:" in task
    assert "json.load(sys.stdin)" in read("roles/wireless/files/wireless.py")


def test_sqm_init_reports_the_active_queues() -> None:
    script = read("roles/packages/templates/sqm.init")
    assert 'EXTRA_COMMANDS="status running"' in script
    assert "status()" in script
    assert "running()" in script
    assert "src: sqm.init" in read("roles/packages/tasks/main.yml")


def test_pure_ap_with_ipv6_warns() -> None:
    assert "network.mode is ap and network.ipv6.enabled is true" in read(
        "roles/network/tasks/apply.yml"
    )


def test_detached_device_helpers_use_setsid() -> None:
    for path in (
        "roles/network/tasks/apply.yml",
        "playbooks/network_guarded.yml",
        "roles/system/handlers/main.yml",
    ):
        text = read(path)
        assert "setsid" in text
        assert "nohup" not in text


def test_external_proxy_does_not_mark_multicast_or_broadcast() -> None:
    script = read("roles/external_proxy/templates/external-proxy.sh.j2")
    assert "224.0.0.0/4" in script
    assert "255.255.255.255/32" in script


def test_live_regressions_cover_seed_config_file_convergence() -> None:
    tasks = read("roles/helpers/tasks/seed_config.yml")
    assert "SeedConfig | Stat the single-file destination" in tasks
    assert "SeedConfig | Read the applied single-file marker" in tasks
    assert "SeedConfig | Record the applied single-file fingerprint" in tasks
    assert "seed_config_file_dest.stat.checksum" in tasks
    assert "seed_config_file_marker[1]" in tasks


def test_live_regressions_cover_adguardhome_normalized_marker() -> None:
    tasks = read("roles/adguardhome/tasks/main.yml")
    assert "SeedConfig" not in tasks
    assert "adguardhome_applied_file" in tasks
    assert "adguardhome.yaml.sha256" in tasks
    assert "seed_config_fingerprint" in tasks


def test_live_regressions_cover_fluentbit_content_type() -> None:
    template = read("roles/fluent_bit/templates/fluent-bit.yaml.j2")
    assert "Content-Type application/json" in template
    assert "application/x-ndjson" not in template


def test_live_regressions_cover_adguardhome_cache_optimistic_off() -> None:
    example = read("inventory/host_vars/example/.config/adguardhome/AdGuardHome.yaml")
    assert "cache_optimistic: false" in example
    assert "cache_optimistic: true" not in example
    assert "cache_optimistic" in read("docs/services.md")


def test_live_regressions_cover_check_mode_package_guards() -> None:
    for path in (
        "roles/packages/tasks/main.yml",
        "roles/monitoring/tasks/main.yml",
        "roles/traffic/tasks/main.yml",
    ):
        assert "not (ansible_check_mode | default(false))" in read(path), path
    packages = read("roles/packages/tasks/main.yml")
    assert "check_mode: false" in packages
    assert "Disable DHCP" not in packages


def test_live_regressions_cover_opennds_network_delta_and_teardown() -> None:
    tasks = read("roles/opennds/tasks/main.yml")
    handler = read("roles/opennds/handlers/main.yml")
    restart = read("roles/opennds/tasks/restart.yml")
    teardown = read("roles/teardown/tasks/main.yml")
    assert "Discard the openNDS staged network change" in tasks
    assert "Discard the openNDS staged DHCP change" in tasks
    assert "tasks/restart.yml" in handler
    assert "uci, -q, revert, network" in restart
    assert "uci, -q, revert, dhcp" in restart
    assert "killall, -9, opennds" in restart
    assert "killall, -9, opennds" in teardown
    assert "force-stop openNDS" in teardown
    assert "revert, dhcp" in teardown


def test_live_regressions_cover_opennds_core_slice_gating() -> None:
    playbook = read("playbooks/openwrt.yml")
    block = playbook.split("- role: opennds", 1)[1].split("- role:", 1)[0]
    assert "network_enabled" in block
    assert "firewall_enabled" in block
    assert "dhcp_enabled" in block


def test_live_regressions_cover_root_key_preflight_before_dropbear() -> None:
    tasks = read("roles/system/tasks/main.yml")
    assert "Check the configured root SSH public key file" in tasks
    assert "Fail when the configured root SSH public key file is missing" in tasks
    assert tasks.index("Fail when the configured root SSH public key file is missing") < tasks.index(
        "Configure dropbear"
    )


def test_live_regressions_use_openwrt_busybox_commands() -> None:
    handler = read("roles/system/handlers/main.yml")
    guard = read("playbooks/network_guarded.yml")
    assert "killall -9 dropbear" in handler
    assert "pkill" not in handler
    assert "kill -9" in guard
    assert "pkill" not in guard


def test_live_regressions_cover_probe_message_and_firewall_validation() -> None:
    probe = read("playbooks/connectivity_probe.yml")
    assert "{{ item }}: ansible_host is" in probe
    assert "{ item }:" not in probe
    validate = read("playbooks/validate_knobs.yml")
    assert "item.dest_port | default('')" in validate
    assert "item.dport" not in validate
    example = read("inventory/host_vars/example/main.yml")
    assert "lan_allow_xproxy_ui" not in example


def test_live_regressions_cover_firewall_validation() -> None:
    tasks = read("roles/firewall/tasks/main.yml")
    restart = tasks.index("Restart the firewall with the new configuration")
    verify = tasks.index("Verify a fresh management connection after the firewall restart")
    fail = tasks.index("Fail with an actionable message when the firewall slice left the host unreachable")
    assert restart < verify < fail
    assert "openwrt_firewall_connection.failed" in tasks
    assert "openwrt_firewall_connection.unreachable" in tasks


def test_mdns_repeater_slice_is_wired() -> None:
    assert read("roles/mdns_repeater/templates/mdns_repeater.j2").splitlines()[0] == "config mdns_repeater 'main'"
    assert "mdns-repeater" in read("roles/teardown/tasks/main.yml")
    assert "mdns_repeater_enabled" in read("playbooks/openwrt.yml")
    assert "mdns_repeater" in read("inventory/knob_schema.yml")
    assert "mdns_repeater" in read("playbooks/validate_knobs.yml")


def test_mdns_repeater_reloads_on_interface_hotplug() -> None:
    hook = read("roles/mdns_repeater/files/mdns-repeater.hotplug.sh")
    assert '[ "$ACTION" = ifup ] || [ "$ACTION" = ifupdate ]' in hook
    assert "config_load mdns_repeater" in hook
    assert "/etc/init.d/mdns-repeater restart" in hook
    tasks = read("roles/mdns_repeater/tasks/main.yml")
    assert "src: mdns-repeater.hotplug.sh" in tasks
    assert "dest: /etc/hotplug.d/iface/60-mdns-repeater" in tasks
    teardown = read("roles/teardown/tasks/main.yml")
    assert "path: /etc/hotplug.d/iface/60-mdns-repeater" in teardown
