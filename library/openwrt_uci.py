#!/usr/bin/python
# -*- coding: utf-8 -*-
"""Idempotent OpenWrt UCI option management."""

from __future__ import annotations

DOCUMENTATION = r"""
---
module: openwrt_uci
short_description: Manage OpenWrt UCI options idempotently
description:
  - Reads the current UCI value before writing, so a converged device reports
    C(changed=false).
  - Supports scalar options, list options and section creation (a section is
    set like any other key: C(key=section.name) with C(value=<type>)).
options:
  key:
    description: Full UCI key, e.g. C(system.@system[0].hostname).
    required: true
    type: str
  value:
    description: Desired value. Required when I(state=present).
    type: raw
  state:
    description: Whether the key must exist with I(value) or be absent.
    default: present
    choices: [present, absent]
    type: str
  list:
    description: Treat I(value) as a UCI list and compare it as a list.
    default: false
    type: bool
  commit:
    description: Commit the containing config file after a change.
    default: true
    type: bool
author:
  - OpenWrt IaC
"""

EXAMPLES = r"""
- name: Set the hostname
  openwrt_uci:
    key: system.@system[0].hostname
    value: OpenWrt

- name: Replace a UCI list
  openwrt_uci:
    key: network.brlan.ports
    value:
      - lan1
      - lan2
    list: true

- name: Remove an option
  openwrt_uci:
    key: opennds.setup.fasremoteip
    state: absent
"""

RETURN = r"""
key:
  description: The managed key.
  returned: always
  type: str
previous:
  description: The value before the change.
  returned: always
  type: raw
"""

import shlex


def get_value(module, uci, key):
    rc, out, _err = module.run_command([uci, "-q", "get", key])
    if rc != 0:
        return None
    return out.rstrip("\n")


def get_list(module, uci, key):
    rc, out, _err = module.run_command([uci, "-q", "show", key])
    if rc != 0 or "=" not in out:
        return None
    raw = out.rstrip("\n").split("=", 1)[1]
    try:
        return shlex.split(raw)
    except ValueError:
        return raw.split()


def set_scalar(module, uci, key, value):
    rc, out, err = module.run_command([uci, "set", f"{key}={value}"])
    if rc != 0:
        module.fail_json(msg=f"uci set {key} failed: {err or out}")


def set_list(module, uci, key, values):
    module.run_command([uci, "-q", "delete", key])
    for value in values:
        rc, out, err = module.run_command([uci, "add_list", f"{key}={value}"])
        if rc != 0:
            module.fail_json(msg=f"uci add_list {key}={value} failed: {err or out}")


def main():
    from ansible.module_utils.basic import AnsibleModule

    module = AnsibleModule(
        argument_spec=dict(
            key=dict(type="str", required=True),
            value=dict(type="raw"),
            state=dict(type="str", default="present", choices=["present", "absent"]),
            list=dict(type="bool", default=False),
            commit=dict(type="bool", default=True),
        ),
        supports_check_mode=True,
    )

    key = module.params["key"]
    state = module.params["state"]
    is_list = module.params["list"]
    commit = module.params["commit"]
    value = module.params["value"]
    uci = module.get_bin_path("uci", required=True)
    config = key.split(".", 1)[0]
    current = get_list(module, uci, key) if is_list else get_value(module, uci, key)
    changed = False

    if state == "absent":
        if current is not None:
            changed = True
            if not module.check_mode:
                rc, out, err = module.run_command([uci, "-q", "delete", key])
                if rc != 0:
                    module.fail_json(msg=f"uci delete {key} failed: {err or out}")
    else:
        if value is None:
            module.fail_json(msg="value is required when state=present")

        if is_list:
            desired = value if isinstance(value, list) else [value]
            desired = [str(item) for item in desired]
            current_list = current if current is not None else []
            if current_list != desired:
                changed = True
                if not module.check_mode:
                    set_list(module, uci, key, desired)
        else:
            desired = str(value)
            if current != desired:
                changed = True
                if not module.check_mode:
                    set_scalar(module, uci, key, desired)

    if changed and commit and not module.check_mode:
        rc, out, err = module.run_command([uci, "commit", config])
        if rc != 0:
            module.fail_json(msg=f"uci commit {config} failed: {err or out}")

    module.exit_json(changed=changed, key=key, previous=current, value=value)


if __name__ == "__main__":
    main()
