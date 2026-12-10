#!/bin/bash -eu

if [ "${BASH_SOURCE[0]}" != "$0" ]
then
  echo "${BASH_SOURCE[0]} must be executed, not sourced"
  return 1 # shouldn't use exit when sourced
fi

function log_progress () {
  if declare -F setup_progress > /dev/null
  then
    setup_progress "configure: $1"
    return
  fi
  echo "configure: $1"
}

if [ "${FLOCKED:-}" != "$0" ]
then
  PARENT="$(ps -o comm= $PPID)"
  if [ "$PARENT" != "setup-rivianusb" ]
  then
    log_progress "STOP: $0 must be called from setup-rivianusb: $PARENT"
    exit 1
  fi

  if FLOCKED="$0" flock -en -E 99 "$0" "$0" "$@" || case "$?" in
  99) echo already running
      exit 99
      ;;
  *)  exit $?
      ;;
  esac
  then
    # success
    exit 0
  fi
fi

ARCHIVE_SYSTEM=${ARCHIVE_SYSTEM:-none}

function check_variable () {
    local var_name="$1"
    if [ -z "${!var_name+x}" ]
    then
        log_progress "STOP: Define the variable $var_name like this: export $var_name=value"
        exit 1
    fi
}

# as of March 2021, Raspberry Pi OS still includes a 3 year old version of
# rsync, which has a bug (https://bugzilla.samba.org/show_bug.cgi?id=10494)
# that breaks archiving from snapshots.
# Check that the default rsync works correctly, and install a newer version
# if needed.
function check_default_rsync {
  if ! hash rsync
  then
    apt install rsync
  fi

  rm -rf /tmp/rsynctest
  mkdir -p /tmp/rsynctest/src /tmp/rsynctest/dst
  echo testfile > /tmp/testfile.dat
  echo testfile.dat > /tmp/filelist
  ln -s /tmp/testfile.dat /tmp/rsynctest/src/
  if rsync -avhRL --remove-source-files --no-perms --omit-dir-times --files-from=/tmp/filelist /tmp/rsynctest/src/ /tmp/rsynctest/dst
  then
    if [ -s /tmp/rsynctest/dst/testfile.dat ] && ! [ -e /tmp/rsynctest/src/testfile.dat ]
    then
      rm -rf /tmp/rsynctest
      return 0
    fi
  fi
  return 1
}

function install_prebuilt_rsync {
  local arch="$(uname -m)"
  if [ "$arch" = "aarch64" ]
  then
    curl -L --fail -o /usr/local/bin/rsync https://github.com/marcone/rsync/releases/download/v3.2.3-arm64/rsync
  elif [[ $arch =~ arm* ]]
  then
    curl -L --fail -o /usr/local/bin/rsync https://github.com/marcone/rsync/releases/download/v3.2.3-rpi/rsync
  else
    log_progress "No prebuilt rsync for '$arch'"
    return 1
  fi
}

function check_rsync {
  if check_default_rsync
  then
    log_progress "rsync seems to work OK"
    return 0
  fi

  log_progress "default rsync doesn't work, installing prebuilt 3.2.3"
  if install_prebuilt_rsync
  then
    chmod a+x /usr/local/bin/rsync
    apt install -y libxxhash0 libssl-dev
    if check_default_rsync
    then
      log_progress "rsync works OK now"
      return 0
    fi
  fi

  log_progress "STOP: rsync doesn't work correctly"
  log_progress "(using '$(which rsync)')"
  exit 1
}

function check_archive_configs () {
    log_progress "Checking archive configs: "

    case "$ARCHIVE_SYSTEM" in
        rsync)
            check_variable "RSYNC_USER"
            check_variable "RSYNC_SERVER"
            check_variable "RSYNC_PATH"
            export ARCHIVE_SERVER="$RSYNC_SERVER"
            check_rsync
            ;;
        rclone)
            check_variable "RCLONE_DRIVE"
            check_variable "RCLONE_PATH"
            export ARCHIVE_SERVER="8.8.8.8" # since it's a cloud hosted drive we'll just set this to google dns
            ;;
        cifs)
            if [ -e /backingfiles/cam_disk.bin ]
            then
              check_variable "SHARE_NAME"
            fi
            check_variable "SHARE_USER"
            check_variable "SHARE_PASSWORD"
            check_variable "ARCHIVE_SERVER"
            check_rsync
            ;;
         nfs)
            if [ -e /backingfiles/cam_disk.bin ]
            then
              check_variable "SHARE_NAME"
            fi
            check_variable "ARCHIVE_SERVER"
            check_rsync
            ;;
        none)
            export ARCHIVE_SERVER=localhost
            ;;
        *)
            log_progress "STOP: Unrecognized archive system: $ARCHIVE_SYSTEM"
            exit 1
            ;;
    esac

    log_progress "done"
}

function get_archive_module () {

    case "$ARCHIVE_SYSTEM" in
        rsync)
            echo "run/rsync_archive"
            ;;
        rclone)
            echo "run/rclone_archive"
            ;;
        cifs)
            echo "run/cifs_archive"
            ;;
         nfs)
            echo "run/nfs_archive"
            ;;
        none)
            echo "run/none_archive"
            ;;
        *)
            log_progress "Internal error: Attempting to configure unrecognized archive system: $ARCHIVE_SYSTEM"
            exit 1
            ;;
    esac
}

function pip3_install () {
  rm -f /usr/lib/$(py3versions -d)/EXTERNALLY-MANAGED
  pip3 install "$@"
}

function check_and_install_temperature_monitor () {
  local install_path="$1"

  if [[ -n "${TEMPERATURE_WARNING:+x}" && ! "$TEMPERATURE_WARNING" =~ ^[+-]?[0-9]+$ ]]
  then
    log_progress "STOP: You're trying to set up a temperature Warning threshold that is not an integer."
    exit 1
  fi
  if [[ -n "${TEMPERATURE_CAUTION:+x}" && ! "$TEMPERATURE_CAUTION" =~ ^[+-]?[0-9]+$ ]]
    then
    log_progress "STOP: You're trying to set up a temperature Caution threshold that is not an integer."
    exit 1
  fi
  if [[ -n "${TEMPERATURE_INTERVAL:+x}" && ( ! "$TEMPERATURE_INTERVAL" =~ ^[0-9]+$ || "$TEMPERATURE_INTERVAL" -lt 1 ) ]]
  then
    log_progress "STOP: You're trying to set up a fixed-interval temperature logging time that is not a positive integer of at least 1 minute."
    exit 1
  fi

  log_progress 'Installing temperature monitor script'
  copy_script run/temperature_monitor "$install_path"

  return 0
}

function check_and_configure_battery () {
  local install_path="$1"

  if [ "${BATTERY_MONITOR_ENABLED:-false}" != "true" ]
  then
    return 0
  fi

  log_progress "Configuring UPS battery monitor"
  # Enable I2C so the fuel gauge can be read (takes effect after a reboot).
  if [ -f "$PICONFIG_PATH" ] && ! grep -q '^dtparam=i2c_arm=on' "$PICONFIG_PATH"
  then
    echo 'dtparam=i2c_arm=on' >> "$PICONFIG_PATH"
    log_progress "enabled I2C in config.txt (reboot required before the battery reading works)"
  fi
  local pkgs=""
  if ! python3 -c 'import smbus' &> /dev/null && ! python3 -c 'import smbus2' &> /dev/null
  then
    pkgs="$pkgs python3-smbus"
  fi
  command -v i2cdetect &> /dev/null || pkgs="$pkgs i2c-tools"
  # gpiod v2 bindings, for reading the X1200 power-loss pin (GPIO6)
  python3 -c 'import gpiod' &> /dev/null || pkgs="$pkgs python3-libgpiod"
  if [ -n "$pkgs" ]
  then
    DEBIAN_FRONTEND=noninteractive apt-get -y --force-yes install $pkgs || \
      log_progress "WARNING: couldn't install:$pkgs"
  fi
  # Let the web server (www-data) read the fuel gauge (I2C) and the X1200
  # power-loss pin (GPIO), so the battery/charging badge works from the web UI.
  usermod -aG i2c www-data 2>/dev/null || true
  usermod -aG gpio www-data 2>/dev/null || true
  copy_script run/read-battery "$install_path"
  copy_script run/battery-status "$install_path"
  copy_script run/battery-watchdog "$install_path"

  # Also fetch the upstream Suptronics x120x scripts (pld-trixie.py, bat.py, ...)
  # so they can be run natively, e.g. 'sudo python3 /root/x120x/pld-trixie.py'.
  # These are pulled from upstream at setup time, not bundled in this repo.
  command -v git &> /dev/null || DEBIAN_FRONTEND=noninteractive apt-get -y --force-yes install git || true
  local x120x_dir=/root/x120x
  if [ -d "$x120x_dir/.git" ]
  then
    git -C "$x120x_dir" pull --ff-only 2>/dev/null || log_progress "couldn't update x120x scripts"
  else
    if git clone --depth 1 https://github.com/suptronics/x120x.git "$x120x_dir" 2>/dev/null
    then
      log_progress "installed Geekworm x120x scripts in $x120x_dir"
    else
      log_progress "WARNING: couldn't fetch Geekworm x120x scripts"
    fi
  fi

  # Pi 5 + UPS HAT: make halt fully drop the 5V rail (POWER_OFF_ON_HALT=1) so the
  # UPS detects the shutdown, cuts battery power (ultra-low standby, pack
  # preserved), and auto-powers-on when input returns. Without this the Pi stays
  # halted-but-powered on the UPS and won't reboot when the car restores power.
  # Idempotent; only on Pi 5-style boards that have rpi-eeprom-config.
  if command -v rpi-eeprom-config &> /dev/null
  then
    if ! rpi-eeprom-config | grep -q '^POWER_OFF_ON_HALT=1'
    then
      log_progress "setting POWER_OFF_ON_HALT=1 so the UPS powers off/on cleanly"
      local eepromcfg
      eepromcfg=$(mktemp)
      rpi-eeprom-config > "$eepromcfg"
      sed -i '/^POWER_OFF_ON_HALT=/d' "$eepromcfg"
      echo 'POWER_OFF_ON_HALT=1' >> "$eepromcfg"
      rpi-eeprom-config --apply "$eepromcfg" || log_progress "WARNING: couldn't set POWER_OFF_ON_HALT"
      rm -f "$eepromcfg"
    fi
  fi
  return 0
}

function install_archive_scripts () {
  local install_path="$1"
  local archive_module="$2"

  log_progress "Installing base archive scripts into $install_path"
  copy_script setup/pi/envsetup.sh "$install_path"
  copy_script run/archiveloop "$install_path"
  copy_script run/check-update "$install_path"
  # Record the version just installed so auto-upgrade compares future remotes
  # against what's actually on disk (instead of assuming the running code is
  # current on its first check, which would skip a pending upgrade).
  if [ -x "$install_path/check-update" ] && [ -d /mutable ]
  then
    "$install_path/check-update" > /mutable/.rivianusb-version 2>/dev/null || true
  fi
  copy_script run/waitforidle "$install_path"
  copy_script run/remountfs_rw "$install_path"
  log_progress "Installing archive module scripts"
  copy_script "$archive_module"/verify-and-configure-archive.sh /tmp
  copy_script "$archive_module"/archive-clips.sh "$install_path"
  copy_script "$archive_module"/connect-archive.sh "$install_path"
  copy_script "$archive_module"/disconnect-archive.sh "$install_path"
  copy_script "$archive_module"/archive-is-reachable.sh "$install_path"
  if [ -n "${MUSIC_SHARE_NAME:+x}" ] && grep -E "cifs|nfs" <<< "$archive_module"
  then
    copy_script "$archive_module"/copy-music.sh "$install_path"
  fi
}

function install_python3_pip () {
  if ! command -v pip3 &> /dev/null
  then
    setup_progress "Installing support for python packages..."
    apt-get --assume-yes install python3-pip
  fi
}

function install_sns_packages () {
  install_python3_pip
  setup_progress "Installing sns python packages..."
  pip3_install boto3
}

function install_matrix_packages () {
  install_python3_pip
  setup_progress "Installing matrix python packages..."
  pip3_install matrix-nio
}

function check_signal_configuration () {
  if [ "${SIGNAL_ENABLED:-false}" = "true" ]
  then
    if [ -z "${SIGNAL_URL+x}" ] || [  "${SIGNALTO_NUM+x}" = "country_code_and_number_configured_with_signal" ] || [  "${SIGNAL_FROM_NUM+x}" = "country_code_and_number_configured_with_signal"  ]
    then
      log_progress "STOP: You're trying to setup Signal but didn't provide a URL."
      log_progress "Define the variables like this:"
      log_progress "export SIGNAL_URL=put_protocol_ip/hostname_portnumber"
      log_progress "export SIGNAL_TO_NUM=put_phone_number_associated_with_signal_including_country_code"
      log_progress "export SIGNAL_FROM_NUM=put_phone_number_associated_with_signal_including_country_code_to_send_to"
      exit 1
    elif [ "${SIGNAL_URL}" = "http://<url>:8080" ] || [  "${SIGNAL_TO_NUM}" = "country_code_and_number_configured_with_signal" ] || [  "${SIGNAL_FROM_NUM}" = "country_code_and_number_configured_with_signal"  ]
    then
      log_progress "STOP: You're trying to setup Signal, but didn't replace the default URL, to number, or from number"
      exit 1
    fi
  fi
}

function check_pushover_configuration () {
  if [ "${PUSHOVER_ENABLED:-false}" = "true" ]
  then
    if [ -z "${PUSHOVER_USER_KEY+x}" ] || [ -z "${PUSHOVER_APP_KEY+x}"  ]
    then
      log_progress "STOP: You're trying to setup Pushover but didn't provide your User and/or App key."
      log_progress "Define the variables like this:"
      log_progress "export PUSHOVER_USER_KEY=put_your_userkey_here"
      log_progress "export PUSHOVER_APP_KEY=put_your_appkey_here"
      exit 1
    elif [ "${PUSHOVER_USER_KEY}" = "put_your_userkey_here" ] || [  "${PUSHOVER_APP_KEY}" = "put_your_appkey_here" ]
    then
      log_progress "STOP: You're trying to setup Pushover, but didn't replace the default User and App key values."
      exit 1
    fi
  fi
}

function check_gotify_configuration () {
  if [ "${GOTIFY_ENABLED:-false}" = "true" ]
  then
    if [ -z "${GOTIFY_DOMAIN+x}" ] || [ -z "${GOTIFY_APP_TOKEN+x}" ] || [ -z "${GOTIFY_PRIORITY+x}" ]
    then
      log_progress "STOP: You're trying to setup Gotify but didn't provide your Domain, App token or priority."
      log_progress "Define the variables like this:"
      log_progress "export GOTIFY_DOMAIN=https://gotify.domain.com"
      log_progress "export GOTIFY_APP_TOKEN=put_your_token_here"
      log_progress "export GOTIFY_PRIORITY=5"
      exit 1
    elif [ "${GOTIFY_DOMAIN}" = "https://gotify.domain.com" ] || [  "${GOTIFY_APP_TOKEN}" = "put_your_token_here" ]
    then
      log_progress "STOP: You're trying to setup Gotify, but didn't replace the default Domain and/or App token values."
      exit 1
    fi
  fi
}

function check_discord_configuration() {
  if [ "${DISCORD_ENABLED:-false}" = "true" ]
  then
    if [ -z "${DISCORD_WEBHOOK_URL+x}" ]
    then
      log_progress "STOP: You're trying to setup Discord but didn't provide your Webhook URL."
      log_progress "Define the variables like this:"
      log_progress "export DISCORD_WEBHOOK_URL=put_your_webhook_url_here"
      exit 1
    elif [ "${DISCORD_WEBHOOK_URL}" = "put_your_webhook_url_here" ]
    then
      log_progress "STOP: You're trying to setup Discord, but didn't replace the default Webhook URL"
      exit 1
    fi
  fi
}

function check_ifttt_configuration () {
  if [ "${IFTTT_ENABLED:-false}" = "true" ]
  then
    if [ -z "${IFTTT_EVENT_NAME+x}" ] || [ -z "${IFTTT_KEY+x}"  ]
    then
      log_progress "STOP: You're trying to setup IFTTT but didn't provide your Event Name and/or key."
      log_progress "Define the variables like this:"
      log_progress "export IFTTT_EVENT_NAME=put_your_event_name_here"
      log_progress "export IFTTT_KEY=put_your_key_here"
      exit 1
    elif [ "${IFTTT_EVENT_NAME}" = "put_your_event_name_here" ] || [  "${IFTTT_KEY}" = "put_your_key_here" ]
    then
      log_progress "STOP: You're trying to setup IFTTT, but didn't replace the default Event Name and/or key values."
      exit 1
    fi
  fi
}

function check_webhook_configuration () {
  if [ "${WEBHOOK_ENABLED:-false}" = "true" ]
  then
    if [ -z "${WEBHOOK_URL+x}"  ]
    then
      log_progress "STOP: You're trying to setup a Webhook but didn't provide your webhook url."
      log_progress "Define the variable like this:"
      log_progress "export WEBHOOK_URL=http://domain/path/"
      exit 1
    elif [ "${WEBHOOK_URL}" = "http://domain/path/" ]
    then
      log_progress "STOP: You're trying to setup a Webhook, but didn't replace the default url."
      exit 1
    fi
  fi
}

function check_slack_configuration () {
  if [ "${SLACK_ENABLED:-false}" = "true" ]
  then
    if [ -z "${SLACK_WEBHOOK_URL+x}"  ]
    then
      log_progress "STOP: You're trying to setup a Slack webhook but didn't provide your webhook url."
      log_progress "Define the variable like this:"
      log_progress "export SLACK_WEBHOOK_URL=http://domain/path/"
      exit 1
    elif [ "${SLACK_WEBHOOK_URL}" = "http://domain/path/" ]
    then
      log_progress "STOP: You're trying to setup a Slack webhook, but didn't replace the default url."
      exit 1
    fi
  fi
}

function check_matrix_configuration () {
  if [ "${MATRIX_ENABLED:-false}" = "true" ]
  then
      if [ -z "${MATRIX_SERVER_URL+x}"  ] || [ -z "${MATRIX_USERNAME+x}"  ] || [ -z "${MATRIX_PASSWORD+x}"  ] || [ -z "${MATRIX_ROOM+x}"  ]
      then
          log_progress "STOP: You're trying to setup Matrix but didn't provide your server URL, username, password or room."
          log_progress "Define the variable like this:"
          log_progress "export MATRIX_SERVER_URL=https://matrix.org"
          log_progress "export MATRIX_USERNAME=put_your_matrix_username_here"
          log_progress "export MATRIX_PASSWORD='put_your_matrix_password_here'"
          log_progress "export MATRIX_ROOM='put_the_matrix_target_room_id_here'"
          exit 1
      elif [ "${MATRIX_USERNAME}" = "put_your_matrix_username_here" ] || [ "${MATRIX_PASSWORD}" = "put_your_matrix_password_here" ] ||[ "${MATRIX_ROOM}" = "put_the_matrix_target_room_id_here" ]
      then
          log_progress "STOP: You're trying to setup Matrix, but didn't replace the default username, password or target room."
          exit 1
      fi
  fi
}

function check_sns_configuration () {
  if [ "${SNS_ENABLED:-false}" = "true" ]
  then
    if [ -z "${AWS_ACCESS_KEY_ID:+x}" ] || [ -z "${AWS_SECRET_ACCESS_KEY:+x}" ] || [ -z "${AWS_SNS_TOPIC_ARN:+x}" ]
    then
      echo "STOP: You're trying to setup AWS SNS but didn't provide your User and/or App key and/or topic ARN."
      echo "Define the variables like this:"
      echo "export AWS_ACCESS_KEY_ID=put_your_accesskeyid_here"
      echo "export AWS_SECRET_ACCESS_KEY=put_your_secretkey_here"
      echo "export AWS_SNS_TOPIC_ARN=put_your_sns_topicarn_here"
      exit 1
    elif [ "${AWS_ACCESS_KEY_ID}" = "put_your_accesskeyid_here" ] || [ "${AWS_SECRET_ACCESS_KEY}" = "put_your_secretkey_here" ] || [ "${AWS_SNS_TOPIC_ARN}" = "put_your_sns_topicarn_here" ]
    then
      echo "STOP: You're trying to setup SNS, but didn't replace the default values."
      exit 1
    fi
  fi
}

function check_telegram_configuration () {
  if [ "${TELEGRAM_ENABLED:-false}" = "true" ]
  then
    if [ -z "${TELEGRAM_BOT_TOKEN+x}"  ] || [ -z "${TELEGRAM_CHAT_ID:+x}" ]
    then
      log_progress "STOP: You're trying to setup Telegram but didn't provide your Bot Token or Chat id."
      echo "Define the variables in config file like this:"
      echo "export TELEGRAM_CHAT_ID=123456789"
      echo "export TELEGRAM_BOT_TOKEN=bot123456789:abcdefghijklmnopqrstuvqxyz987654321"
      exit 1
    elif [ "${TELEGRAM_BOT_TOKEN}" = "bot123456789:abcdefghijklmnopqrstuvqxyz987654321" ] || [ "${TELEGRAM_CHAT_ID}" = "123456789" ]
    then
      log_progress "STOP: You're trying to setup Telegram, but didn't replace the default values."
      exit 1
    fi
  fi
}

function configure_pushover () {
  # remove legacy file
  rm -f /root/.rivianCamPushoverCredentials

  if [ "${PUSHOVER_ENABLED:-false}" = "true" ]
  then
    log_progress "Pushover enabled"
  else
    log_progress "Pushover not enabled."
  fi
}

function configure_gotify () {
  # remove legacy file
  rm -f /root/.rivianCamGotifySettings

  if [ "${GOTIFY_ENABLED:-false}" = "true" ]
  then
    log_progress "Gotify enabled."
  else
    log_progress "Gotify not enabled."
  fi
}

function configure_discord () {
  if [ "${DISCORD_ENABLED:-false}" = "true" ]
  then
    log_progress "Discord enabled."
  else
    log_progress "Discord not enabled."
  fi
}

function configure_ifttt () {
  # remove legacy file
  rm -f /root/.rivianCamIftttSettings

  if [ "${IFTTT_ENABLED:-false}" = "true" ]
  then
    log_progress "IFTTT enabled."
  else
    log_progress "IFTTT not enabled."
  fi
}

function configure_telegram () {
  if [ "${TELEGRAM_ENABLED:-false}" = "true" ]
  then
    log_progress "Telegram enabled."
  else
    log_progress "Telegram not enabled."
  fi
}

function configure_webhook () {
  # remove legacy file
  rm -f /root/.rivianCamWebhookSettings

  if [ "${WEBHOOK_ENABLED:-false}" = "true" ]
  then
    log_progress "Webhook enabled."
  else
    log_progress "Webhook not enabled."
  fi
}

function configure_slack () {
  if [ "${SLACK_ENABLED:-false}" = "true" ]
  then
    log_progress "Slack enabled."
  else
    log_progress "Slack not enabled."
  fi
}

function configure_matrix () {
  if [ "${MATRIX_ENABLED:-false}" = "true" ]
  then
    log_progress "Enabling Matrix"
    install_matrix_packages
  else
    log_progress "Matrix not configured."
  fi
}

function configure_sns () {
  # remove legacy file
  rm -f /root/.rivianCamSNSTopicARN

  if [ "${SNS_ENABLED:-false}" = "true" ]
  then
    log_progress "Enabling SNS"
    mkdir -p /root/.aws

    rm -f /root/.aws/credentials

    echo "[default]" > /root/.aws/config
    echo "region = $AWS_REGION" >> /root/.aws/config

    install_sns_packages
  else
    log_progress "SNS not configured."
  fi
}

function check_and_configure_pushover () {
  check_pushover_configuration

  configure_pushover
}

function check_and_configure_gotify () {
  check_gotify_configuration

  configure_gotify
}

function check_and_configure_discord () {
  check_discord_configuration

  configure_discord
}

function check_and_configure_ifttt () {
  check_ifttt_configuration

  configure_ifttt
}

function check_and_configure_webhook () {
  check_webhook_configuration

  configure_webhook
}

function check_and_configure_slack () {
  check_slack_configuration

  configure_slack
}

function check_and_configure_matrix () {
  check_matrix_configuration

  configure_matrix
}

function check_and_configure_telegram () {
  check_telegram_configuration

  configure_telegram
}

function check_and_configure_sns () {
  check_sns_configuration

  configure_sns
}

function install_push_message_scripts() {
  local install_path="$1"
  copy_script run/send-push-message "$install_path"
  copy_script run/send_sns.py "$install_path"
  copy_script run/send_matrix.py "$install_path"
}

function configure_secondary_wifi () {
  # Optional fallback WiFi (e.g. the car's hotspot) on wlan0, lower priority than
  # the primary so the Pi prefers home WiFi in range and falls back to this --
  # keeping it online (and uploading over the VPN) while away from home. The
  # password is written to a root-only (0600) netplan file.
  [ -n "${SECONDARY_SSID:-}" ] || return 0
  if [ -z "${SECONDARY_WIFIPASS:-}" ]
  then
    log_progress "SECONDARY_SSID set but SECONDARY_WIFIPASS missing; skipping secondary WiFi"
    return 0
  fi
  local slug metric file
  slug=$(printf '%s' "$SECONDARY_SSID" | tr -cd '[:alnum:]' | tr '[:upper:]' '[:lower:]')
  [ -n "$slug" ] || slug=secondary
  metric="${SECONDARY_WIFI_METRIC:-700}"
  file="/etc/netplan/96-rivian-${slug}.yaml"
  ( umask 077
    cat > "$file" <<EOF
network:
  version: 2
  wifis:
    wlan-${slug}:
      renderer: NetworkManager
      match:
        name: "wlan0"
      dhcp4: true
      dhcp4-overrides:
        route-metric: ${metric}
      access-points:
        "${SECONDARY_SSID}":
          password: "${SECONDARY_WIFIPASS}"
EOF
  )
  chmod 600 "$file"
  netplan generate 2>/dev/null || log_progress "netplan: issue generating secondary WiFi config"
  log_progress "configured secondary WiFi '${SECONDARY_SSID}' (route-metric ${metric})"
}

function install_wireguard () {
  # Prepare for WireGuard even before a config exists, so a single 'setup-
  # rivianusb upgrade' gets everything ready and you just drop your client config
  # in afterwards. Installs wireguard-tools, creates the drop folder on the data
  # drive, and points /etc/wireguard/wg0.conf at it -- so placing your router's (or
  # other) client config at /mutable/wireguard/wg0.conf and rebooting is all it
  # takes. The config holds a private key and is never stored in this repo;
  # /mutable is on the data drive, so it also survives an OS reflash.

  # Tools (idempotent).
  if ! command -v wg-quick &> /dev/null
  then
    DEBIAN_FRONTEND=noninteractive apt-get -y --force-yes install wireguard-tools \
      || log_progress "WireGuard: couldn't install wireguard-tools"
  fi

  # Drop folder for the (user-provided) client config.
  install -d -m 700 /mutable/wireguard

  # Point /etc/wireguard/wg0.conf at the drop folder so a config placed there is
  # picked up with no further setup. Only (re)create the link if it isn't already
  # a real user-managed file.
  install -d -m 700 /etc/wireguard
  if [ ! -e /etc/wireguard/wg0.conf ] || [ -L /etc/wireguard/wg0.conf ]
  then
    ln -sfn /mutable/wireguard/wg0.conf /etc/wireguard/wg0.conf
  fi

  # Boot-time bring-up (only acts if a config has been dropped).
  copy_script run/rivianusb-vpn-up /root/bin
  cat << 'EOF' > /lib/systemd/system/rivianusb-vpn.service
[Unit]
Description=RivianUSB: bring up WireGuard tunnel if configured
After=network-online.target NetworkManager.service
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/root/bin/rivianusb-vpn-up
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
  systemctl enable rivianusb-vpn.service 2>/dev/null || true

  # Dispatcher that (re)brings-up the tunnel when an interface comes up -- boot
  # race, or a WiFi switch between home and the car hotspot. Also only acts if a
  # config exists, so installing it now is harmless.
  if [ -d /etc/NetworkManager/dispatcher.d ]
  then
    copy_script run/rivianusb-vpn-dispatch /tmp
    install -m 755 -o root -g root /tmp/rivianusb-vpn-dispatch \
      /etc/NetworkManager/dispatcher.d/50-rivianusb-vpn
    rm -f /tmp/rivianusb-vpn-dispatch
  fi

  if [ -f /mutable/wireguard/wg0.conf ]
  then
    log_progress "WireGuard: config present; tunnel will come up at boot"
  else
    log_progress "WireGuard: ready -- drop your client config at /mutable/wireguard/wg0.conf (chmod 600) and reboot"
  fi
}

function install_wifi_notify () {
  local install_path="$1"

  # Boot-time wlan0 bring-up + a "booted" push, plus a NetworkManager dispatcher
  # that sends a "connected to WiFi" push whenever wlan0 comes up. Both call
  # send-push-message, so they no-op unless a notifier is configured.
  copy_script run/rivianusb-wifi-up "$install_path"

  # SOURCE_DIR is populated by the copy_script call above.
  if [ -d /etc/NetworkManager/dispatcher.d ]
  then
    cp "${SOURCE_DIR}/run/rivianusb-wifi-notify" \
      /etc/NetworkManager/dispatcher.d/90-rivianusb-wifi-notify
    chown root:root /etc/NetworkManager/dispatcher.d/90-rivianusb-wifi-notify
    chmod 755 /etc/NetworkManager/dispatcher.d/90-rivianusb-wifi-notify
    systemctl enable NetworkManager-dispatcher.service 2>/dev/null || true
  fi

  systemctl disable rivianusb-wifi-up.service 2>/dev/null || true
  cat << EOF > /lib/systemd/system/rivianusb-wifi-up.service
[Unit]
Description=RivianUSB: bring wlan0 online and send booted notification
After=NetworkManager.service network.target time-sync.target
Wants=NetworkManager.service

[Service]
Type=oneshot
ExecStart=/bin/bash $install_path/rivianusb-wifi-up
TimeoutStartSec=180

[Install]
WantedBy=multi-user.target
EOF
  systemctl enable rivianusb-wifi-up.service 2>/dev/null || true
}

if [[ $EUID -ne 0 ]]
then
    log_progress "STOP: Run sudo -i."
    exit 1
fi

mkdir -p /root/bin

check_and_install_temperature_monitor /root/bin
check_and_configure_battery /root/bin
check_and_configure_pushover
check_and_configure_gotify
check_and_configure_ifttt
check_and_configure_discord
check_and_configure_webhook
check_and_configure_slack
check_and_configure_matrix
check_and_configure_telegram
check_and_configure_sns
install_push_message_scripts /root/bin
install_wifi_notify /root/bin
copy_script run/add-wifi-network /root/bin
configure_secondary_wifi
install_wireguard

check_archive_configs

rm -f /root/rivianusb.conf

archive_module="$( get_archive_module )"
log_progress "Using archive module: $archive_module"

install_archive_scripts /root/bin "$archive_module"
/tmp/verify-and-configure-archive.sh

systemctl disable rivianusb.service || true

cat << EOF > /lib/systemd/system/rivianusb.service
[Unit]
Description=RivianUSB archiveloop service
DefaultDependencies=no
After=mutable.mount backingfiles.mount

[Service]
Type=simple
ExecStart=/bin/bash /root/bin/archiveloop
Restart=always

[Install]
WantedBy=backingfiles.mount
EOF

systemctl enable rivianusb.service
