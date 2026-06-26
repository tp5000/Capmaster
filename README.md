
> **Advanced BetterCap Menu Interface for Authorized Penetration Testing**

---

## ⚠️ Disclaimer

> **This tool is strictly for educational purposes and authorized penetration testing only.**
> Using this tool against any system without explicit written permission is illegal and
> unethical. The author is not responsible for any misuse or damage caused by this tool.
> Always obtain proper authorization before testing any network or system.

---

## 📖 Table of Contents

- [Overview](#-overview)
- [Features](#-features)
- [Attack Modules](#-attack-modules)
- [Requirements](#-requirements)
- [Installation](#-installation)
- [Usage](#-usage)
- [Menu Structure](#-menu-structure)
- [Configuration](#-configuration)
- [File Structure](#-file-structure)
- [Changelog](#-changelog)
- [Troubleshooting](#-troubleshooting)

---

## 🔍 Overview

**CapMaster** is a feature-rich Bash-based menu interface for
[BetterCap](https://www.bettercap.org/) — the powerful network attack and
monitoring framework. CapMaster wraps BetterCap's caplet system with a clean,
interactive TUI (Terminal User Interface), allowing penetration testers to
launch complex network attacks with simple menu selections.

CapMaster handles all caplet generation automatically, provides live output
during attacks, manages cleanup on exit, and saves reports and captures
automatically.

---

## ✨ Features

- 🖥️ **Interactive TUI** — Color-coded terminal menu with runtime stats
- 🔧 **Auto Caplet Builder** — Safe caplet generation with empty-value protection
- 🌐 **30 Attack Modules** — From ARP spoof to Evil Twin portals
- 📡 **Network Scanner** — Auto-detect targets with nmap + ARP fallback
- 🛡️ **Gateway Detection** — 4-method fallback chain for reliable detection
- ⌨️ **CTRL+C Safe** — Clean interrupt handling for scans and attacks
- 📁 **Auto Reporting** — Saves captures, logs, and credentials automatically
- 🔄 **Live Output** — Real-time BetterCap output during active attacks
- 🐍 **Phishing Portals** — Built-in Python HTTP servers for credential capture
- 📶 **WiFi Attacks** — Deauth, evil twin, handshake capture and crack
- 🦷 **BLE Support** — Bluetooth LE scanning and HID injection

---

## ⚔️ Attack Modules

### Network Attacks (15 modules)

| # | Attack | Description |
|---|--------|-------------|
| 1 | **ARP Spoofing / MITM** | Full duplex, one-way, or ARP + sniff |
| 2 | **DNS Spoofing** | Redirect any domain to custom IP |
| 3 | **Network Sniffer** | Passive, active, credential, protocol filter |
| 4 | **HTTP/HTTPS Proxy** | Transparent proxy, SSL strip, JS inject |
| 5 | **WiFi Attacks** | Recon, deauth, probe monitor, handshake, evil twin |
| 6 | **HTTPS Downgrade** | Force HTTPS connections to plain HTTP |
| 7 | **Credential Harvesting** | HTTP forms, FTP, Telnet, all protocols |
| 8 | **Network Recon** | Host discovery, service scan, mDNS, UPnP |
| 9 | **DHCP Spoofing** | Rogue DHCPv6 server |
| 10 | **TCP Proxy** | Transparent TCP proxy on any port |
| 11 | **Event Monitor** | Real-time all events, HTTP, DNS, full MITM |
| 12 | **BLE Scanner** | Bluetooth LE recon and enumeration |
| 13 | **HID Attack** | BLE keystroke injection |
| 14 | **REST API Server** | BetterCap WebUI with credentials |
| 15 | **Custom Caplet** | Run existing files, write inline, interactive |

### Advanced Attacks (15 modules)

| # | Attack | Description |
|---|--------|-------------|
| 16 | **Multi-Target ARP** | MITM multiple hosts simultaneously |
| 17 | **Session Hijacking** | Cookie, auth token, Set-Cookie capture |
| 18 | **SSL Strip + Cred Grab** | Auto-extract credentials post SSL strip |
| 19 | **DNS Phishing Portal** | Facebook / Google / Generic fake login |
| 20 | **Evil Twin + Portal** | Rogue AP with captive portal credential capture |
| 21 | **Port Scanner** | Quick / Full / Service / OS / Vuln scan modes |
| 22 | **OS Fingerprinting** | Detect target operating system via nmap |
| 23 | **SMB Enumeration** | Shares, users, OS via smb-enum scripts |
| 24 | **DNS Recon** | A, AAAA, MX, NS, TXT, SOA record lookup |
| 25 | **WiFi Handshake + Crack** | Capture WPA2 handshake + aircrack-ng |
| 26 | **ARP DoS** | Disconnect target from network |
| 27 | **ICMP Flood** | Ping flood denial of service |
| 28 | **BeEF Hook Inject** | Inject BeEF JavaScript hook into HTTP pages |
| 29 | **Bandwidth Limiter** | Throttle target using TC + ARP spoof |
| 30 | **Sniff All Credentials** | Multi-protocol credential capture with regex |

---

## 📋 Requirements

### System Requirements

- **OS:** Linux (Kali, Parrot, Ubuntu, Debian, Arch)
- **Shell:** Bash 4.0+
- **Privileges:** Root / sudo required
- **Architecture:** x86_64 / ARM

### Required Dependencies

| Tool | Purpose | Install |
|------|---------|---------|
| `bettercap` | Core attack engine | `apt-get install bettercap` |
| `nmap` | Port scanning & recon | `apt-get install nmap` |
| `python3` | Phishing portal servers | `apt-get install python3` |
| `ip` | Interface & route info | Built-in (iproute2) |
| `awk` / `grep` / `sed` | Text processing | Built-in |
| `curl` / `wget` | HTTP requests | `apt-get install curl wget` |
| `screen` / `tmux` | Session management | `apt-get install screen tmux` |

### Optional Dependencies

| Tool | Purpose | Install |
|------|---------|---------|
| `aircrack-ng` | WiFi handshake cracking | `apt-get install aircrack-ng` |
| `hping3` | ICMP/TCP/UDP flood attacks | `apt-get install hping3` |
| `macchanger` | MAC address spoofing | `apt-get install macchanger` |
| `dnsutils` | DNS tools (dig) | `apt-get install dnsutils` |
| `hashcat` | Advanced password cracking | `apt-get install hashcat` |
| `john` | John the Ripper | `apt-get install john` |
| `tshark` | Wireshark CLI capture | `apt-get install tshark` |

---

## 🚀 Installation

### Method 1: Quick Install

```bash
# Clone or download
git clone https://github.com/yourusername/capmaster.git
cd capmaster

# Make executable
chmod +x capmaster.sh

# Run as root
sudo ./capmaster.sh
