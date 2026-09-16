#!/bin/sh
# NetBird updater script

# Prevent sourcing
case "${0##*/}" in
    sh|-sh|ash|-ash|bash|-bash)
        echo "Error: This script must be executed directly, not sourced."
        echo "Usage: netbird-update.sh <command> [options]"
        return 1
        ;;
esac

set -eu
repo="netbirdio/netbird"
netbird_bin="$(command -v netbird)"
backup_bin="${netbird_bin}.bak"
gh_proxy=""

# Show help message
print_help() {
  echo "Usage: $0 <check|update> [-p URL | --proxy=URL]"
  echo ""
  echo "Commands:"
  echo "  check         Check installed and latest versions"
  echo "  update        Update NetBird to latest version"
  echo ""
  echo "Options:"
  echo "  -p URL        Use GitHub proxy for downloads"
  echo "  --proxy=URL   Use GitHub proxy for downloads"
  echo ""
  echo "Examples:"
  echo "  $0 check"
  echo "  $0 update"
  echo "  $0 -p https://mirror.ghproxy.com update"
  echo "  $0 update --proxy=https://mirror.ghproxy.com"
}

# Validate URL format
validate_url() {
  local url="$1"
  case "$url" in
    http://*|https://*)
      # Check if URL ends with /
      case "$url" in
        */) return 1 ;;
      esac
      # Basic validation: check if URL has domain part
      domain="${url#http://}"
      domain="${domain#https://}"
      if [ -z "$domain" ] || [ "$domain" = "$url" ]; then
        return 1
      fi
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

# Parse arguments
command=""
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help)
      print_help
      exit 0
      ;;
    check|update)
      if [ -n "$command" ]; then
        echo "Error: Multiple commands specified"
        exit 1
      fi
      command="$1"
      shift
      ;;
    -p)
      shift
      if [ $# -eq 0 ]; then
        echo "Error: -p requires a URL argument"
        exit 1
      fi
      if ! validate_url "$1"; then
        echo "Error: Invalid proxy URL format: $1"
        echo "URL must start with http:// or https:// and not end with /"
        exit 1
      fi
      gh_proxy="$1"
      shift
      ;;
    --proxy=*)
        proxy_url="${1#*=}"
        if [ -z "$proxy_url" ]; then
            echo "Error: --proxy= requires a URL value"
            exit 1
        fi
        if ! validate_url "$proxy_url"; then
            echo "Error: Invalid proxy URL format: $proxy_url"
            echo "URL must start with http:// or https:// and not end with /"
            exit 1
        fi
        gh_proxy="$proxy_url"
        unset proxy_url
        shift
        ;;
    *)
      echo "Invalid argument: $1"
      print_help
      exit 1
      ;;
  esac
done

# Validate command
if [ -z "$command" ]; then
  echo "Error: No command specified"
  print_help
  exit 1
fi

# Validate proxy usage
if [ "$command" = "check" ] && [ -n "$gh_proxy" ]; then
  echo "Proxy not supported with 'check' command"
  print_help
  exit 1
fi

# Detect platform
case "$(uname -m)" in
  aarch64) platform="linux_arm64" ;;
  armv7|armv7l) platform="linux_armv7" ;;
  x86_64|amd64) platform="linux_amd64" ;;
  *) echo "Unsupported architecture"; exit 1 ;;
esac

# Get versions
if [ -x "$netbird_bin" ]; then
  current_ver=$("$netbird_bin" version 2>/dev/null | awk '{print $NF}' | sed 's/^v//')
else
  current_ver=""
fi

api_url="https://api.github.com/repos/$repo/releases/latest"

fetch_release() {
    local url="$1"
    local out="$2"
    local code

    code=$(curl -4 -sS -L -o "$out" -w '%{http_code}' --connect-timeout 10 --max-time 20 "$url" 2>/dev/null) || code="000"
    printf '%s\n' "$code"
}

api_resp=$(mktemp 2>/dev/null) || api_resp="/tmp/api_resp.$$"
api_status=$(fetch_release "$api_url" "$api_resp" 2>/dev/null)

if [ "$api_status" = "000" ]; then
    echo "Failed to fetch release information (connection timeout)"
    rm -f "$api_resp" 2>/dev/null || true
    exit 1
fi

if [ "$(wc -c < "$api_resp")" -eq 0 ]; then
    echo "Failed to fetch release information (empty response)"
    rm -f "$api_resp" 2>/dev/null || true
    exit 1
fi

latest_ver=$(jsonfilter -i "$api_resp" -e '@.tag_name' 2>/dev/null | sed 's/^v//')
if [ -z "$latest_ver" ]; then
  echo "Failed to parse version from API response"
  rm -f "$api_resp" 2>/dev/null || true
  exit 1
fi

download_url=$(jsonfilter -i "$api_resp" -e "@.assets[@.name~'_${platform}.tar.gz$'].browser_download_url" 2>/dev/null)
if [ -z "$download_url" ]; then
  echo "Failed to parse download URL for platform: $platform"
  rm -f "$api_resp" 2>/dev/null || true
  exit 1
fi

rm -f "$api_resp" 2>/dev/null || true

# Execute command
case "$command" in
  check)
    [ -n "$current_ver" ] && echo "Installed : v$current_ver" || echo "Installed : (not installed)"
    echo "Latest    : v$latest_ver"
    echo "URL       : $download_url"
    exit 0
    ;;
  update)
    tmp="$(mktemp -d)" || { echo "Failed to create temp directory"; exit 1; }
    cd "$tmp" || { rm -rf "$tmp"; exit 1; }

    # Download and extract with retry logic
    download_success=0
    current_proxy="$gh_proxy"

    while [ $download_success -eq 0 ]; do
      final_url="$download_url"
      [ -n "$current_proxy" ] && final_url="${current_proxy}/${download_url}"

      echo "Downloading from: $final_url"

      if wget -O - "$final_url" | tar -xz 2>/dev/null && [ -f netbird ]; then
        download_success=1
      else
        echo ""
        echo "Download/extract failed."

        # If proxy was used, offer retry options
        if [ -n "$current_proxy" ]; then
          echo ""
          echo "Current proxy: $current_proxy"
          echo ""
          echo "Retry options:"
          echo "  1) Use a different proxy URL"
          echo "  2) Try without proxy (direct connection)"
          echo "  3) Exit"
          echo ""

          echo -n "Choose option [default: 2]: " >&2
          read -r retry_choice < /dev/tty
          retry_choice="${retry_choice:-2}"

          case "$retry_choice" in
            1)
              echo -n "Enter new proxy URL: " >&2
              read -r new_proxy < /dev/tty
              if validate_url "$new_proxy"; then
                current_proxy="$new_proxy"
                echo "Retrying with new proxy..."
              else
                echo "Invalid proxy URL format."
                current_proxy=""
                echo "Retrying without proxy..."
              fi
              ;;
            2)
              current_proxy=""
              echo "Retrying without proxy..."
              ;;
            *)
              echo "Download cancelled."
              cd - >/dev/null
              rm -rf "$tmp"
              exit 1
              ;;
          esac
        else
          # No proxy was used, just fail
          echo "Download failed. Please check your network connection."
          cd - >/dev/null
          rm -rf "$tmp"
          exit 1
        fi
      fi
    done

    service netbird stop 2>/dev/null

    cp "$netbird_bin" "$backup_bin" 2>/dev/null
    mv netbird "$netbird_bin"
    chmod +x "$netbird_bin"

    service netbird start 2>/dev/null

    echo "Verifying update..."
    timeout=10
    elapsed=0
    while [ $elapsed -lt $timeout ]; do
      new_ver=$("$netbird_bin" version 2>/dev/null | awk '{print $NF}' | sed 's/^v//')
      [ -n "$new_ver" ] && break
      sleep 1
      elapsed=$((elapsed + 1))
    done

    if [ $elapsed -ge $timeout ]; then
      echo "Update verification timeout (waited ${timeout}s). Rolling back..."
      mv "$backup_bin" "$netbird_bin"
      chmod +x "$netbird_bin"
      service netbird restart
      echo "Update failed and rolled back."
      exit 1
    elif [ "$new_ver" != "$latest_ver" ]; then
      echo "Version mismatch (installed: v$new_ver, expected: v$latest_ver). Rolling back..."
      mv "$backup_bin" "$netbird_bin"
      chmod +x "$netbird_bin"
      service netbird restart
      echo "Update failed and rolled back."
    else
      echo "Update successful: v$new_ver"
      rm -f "$backup_bin"
    fi

    rm -rf "$tmp"
    ;;
esac
