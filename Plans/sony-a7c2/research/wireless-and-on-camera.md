# Sony A7C II (ILCE-7CM2): wireless integration and on-camera files

Research date: 22 December 2026. Target: a native macOS app (macOS 14+, Apple silicon, ad-hoc signed, not sandboxed).
USB, the Camera Remote SDK and file metadata are covered by other reports. No camera was contacted for this work, so everything here comes from documents, source code and other people's measurements.

## How to read the claims

| Mark | Meaning |
|---|---|
| **Confirmed, 7CM2** | Sony's ILCE-7CM2 documentation says so, or somebody measured it on a real ILCE-7CM2 (linked) |
| **Advertised, 7CM2** | A real ILCE-7CM2 on firmware 2.01 lists the operation or property, but nobody has shown it working there. The α6700 lists operations that it then rejects, so this is not proof |
| **Confirmed, other body** | Works on the named Sony body |
| **Inferred** | Reasoned from the evidence given |
| **Unknown** | Not found |

The best source for this body is [shutter-bridge][sb], an iPhone app developed against a real α7C II on firmware 2.01. Its [spike findings][sbf] log timings, and its [fixtures][sbfix] hold the camera's raw PTP replies. I decoded the DeviceInfo and ExtDeviceInfo fixtures for this report. That repository has no licence file, so use its facts and do not copy its code.

## 1. Summary

| Capability | Without a cable | Status |
|---|---|---|
| Camera sends stills and proxies to an FTP server in Lutty as they are shot | Yes, with documented settings | **Confirmed, 7CM2** for the camera side. Which FTP commands it sends is **Unknown** |
| Load a look into the camera from the Mac | By card, yes. Over Wi-Fi, probably | Card **Confirmed, 7CM2**. Wi-Fi **Advertised, 7CM2**, working on α6700 |
| List and copy the whole card over Wi-Fi | Yes, 10 to 17 MB/s | **Confirmed, 7CM2** (measured) |
| Turn the camera's Wi-Fi on over Bluetooth and join it | Yes, about 14 s to an open port | **Confirmed, 7CM2** (measured) |
| Shutter, record and focus over Bluetooth | Yes | **Confirmed, 7CM2** |
| Set the clock and geotag over Bluetooth | Yes, 1-second fields | Service **Confirmed, 7CM2**. Packet layouts from other bodies |
| Live view and remote settings over Wi-Fi without the SDK | Yes | **Confirmed, other body** (α6700). **Advertised, 7CM2** |
| Use the Mac as an RTMP or SRT receiver for the camera, up to 4K30 | Probably | Camera feature **Confirmed, 7CM2**. Mac end **Inferred** |
| Run our own software on the camera | No sanctioned way | **Confirmed** limit |

### Firmware baseline

Require **2.00 or later**. The latest found is 2.01 (2025-11-11). (**Confirmed, 7CM2**: [Sony firmware page, Japanese][fw])

Version 2.00 (2025-04-22) added network streaming, FTP reservation during writing, auto-FTP of protected images, better quality with user LUTs, clip flags, automatic stills from Shot Marks, custom grid lines (paid licence), 20 IPTC presets and direct upload to Creators' Cloud. It removed WEP and WPA.

Radio: Wi-Fi 802.11 a/b/g/n/ac on 2.4 and 5 GHz (some regional units are 2.4 GHz only) and Bluetooth 4.2. (**Confirmed, 7CM2**: [specifications][spec])

## 2. FTP

### 2.1 What the camera does

All rows are **Confirmed, 7CM2** from the [ILCE-7CM2 FTP Help Guide][ftp] unless noted.

| Topic | Detail |
|---|---|
| Menu | MENU → Network → FTP Transfer → FTP Transfer Func. |
| Items there | FTP Function, Server Setting (up to 9), Auto FTP Transfer, Auto FTP Target, FTP Transfer (batch), RAW+J/H Transfer Target, Transfer Target (proxy), Protect Image in FTP transfer, FTP Power Save, result and error displays, Save/Load FTP Settings |
| Automatic stills | All, or Protect Only (2.00+) |
| Automatic movies | All, Only Shot Mark, or Protect Only (2.00+) |
| Still types | JPEG, HEIF, RAW. For RAW+J/H choose JPEG & HEIF, RAW, or both |
| Movie types | XAVC HS, XAVC S, XAVC S-I. Choose Proxy Only, Original Only, or Proxy & Original |
| Batch transfer | By date, folder or media; still or movie; rating, Shot Mark, protected; not yet transferred or failed. Up to 100 hand-picked files |
| Custom key | FTP Trans. (This Img.) sends the image on screen |
| Background | Shooting and playback continue during transfer |
| No server | Items queue and go when the connection returns. Powering off mid-transfer resumes at the next power-on |
| Queue is lost when | the card or battery is removed, or a USB mass-storage connection is made |
| Interrupted file | It is sent again with an `_n` suffix, **even when same-name files are set to overwrite** |
| Not available during | network streaming or USB streaming |
| Power saving | FTP Power Save drops Wi-Fi when idle and reconnects for each transfer |
| Wired | USB-LAN adapters and USB tethering also carry FTP, and disable Wi-Fi |

Server Setting fields:

| Field | Limits and behaviour |
|---|---|
| Display name | 8 characters |
| Host name | name or IP, up to 255 characters: letters, digits, `-`, `.` |
| Port | 0 to 65535 |
| Secure Protocol | On is **explicit FTPS (FTPES)**. The guide offers no SFTP on this body |
| Root Certificate Error | Connect, or Does Not Connect |
| Directory | up to 128 characters |
| Directory Hierarchy | Standard puts files straight in the directory. Same as in Camera creates for example `A/DCIM/100MSDCF/DSC00001.JPG` |
| Same File Name | overwrite, or keep both (`_1` appended) |
| User, password | 64 characters each |
| Passive Mode | On for passive, Off for active |

**Proxy formats** (**Confirmed, 7CM2**: [proxy settings][proxy]): XAVC HS HD, 1920×1080 HEVC 10-bit 4:2:0 at 16 or 9 Mbps, or XAVC S HD, 1280×720 H.264 8-bit at 6 Mbps. There is no proxy at 100/120p or with XAVC S-I. For S-Log3 work choose the 10-bit HEVC proxy.

**TLS.** Sony lists ECDHE-ECDSA, ECDHE-RSA, DHE-RSA and RSA suites with AES-128/256 (GCM and CBC). All are TLS 1.2 or older, so a server that offers only TLS 1.3 will fail. (**Confirmed** for Sony's FTP-capable range: [Sony FTPS notes][ftps])

**Root certificate.** Put a PEM file named `cacert.pem`, at most 1 MB, at the root of the card. Import with MENU → Network → Network Option → Import Root Certificate → FTP Function. A network reset erases it. (**Confirmed, 7CM2**: [import root certificate][cert]) One [older-body report][epvuc] never got a self-made CA accepted. Whether the 7CM2 accepts one is **Unknown**. Setting Root Certificate Error to Connect should avoid the problem, but gives encryption without checking the server (**Inferred**).

### 2.2 Can Lutty be the server?

Yes. (**Inferred** for the 7CM2, with strong precedent)

- Sony's own [Transfer & Tagging][tt] phone app *is* an FTP server the camera sends to. It lists the 7CM2 and writes the server settings into the camera over Bluetooth.
- [sony-photos-sync][sps] is a macOS menu-bar FTP server for Sony cameras on port 2121, built on pyftpdlib.
- [Alpha-FTP-Receiver][afr] does the same for an α1 II: port 2121, passive, not secure, directory `/`.
- [An A7 IV user][ruz] sends to SFTPGo on a Mac through a phone hotspot.

**Which FTP commands Sony bodies issue is Unknown.** I found no public session log. Because generic servers work, implement the common subset below and log every verb in the first test session.

| Group | Verbs | Notes |
|---|---|---|
| Login | USER, PASS, QUIT, REIN | Per-camera user name, so one server can tell cameras apart |
| Negotiation | SYST, FEAT, OPTS (UTF8), TYPE (A and I), MODE S, STRU F, NOOP, STAT, HELP | Answer `215 UNIX Type: L8`. Never fail NOOP |
| Directories | PWD, CWD, CDUP, MKD, RMD | MKD on an existing folder must not end the session. Needed for Same as in Camera |
| Data channel | PASV, EPSV, PORT, EPRT | In PASV return the local address of the *control connection*, not the first interface. Reject PORT or EPRT to an address other than the client's |
| Transfer | STOR, APPE, REST, ABOR, ALLO | Send `226` only after the file is flushed and closed |
| Queries | LIST, NLST, MLSD, MLST, SIZE, MDTM, MFMT | Same-name handling probably needs SIZE or a listing (**Inferred**) |
| Renames | RNFR, RNTO, DELE | In case the camera uploads under a temporary name (**Unknown**) |
| TLS | AUTH TLS, PBSZ 0, PROT P | Do not require TLS session reuse on data connections. The older-body report had to turn that off |

Server behaviour to build (**Inferred** unless linked above):

1. Write to a hidden partial file and rename on `226`, so `FolderWatcher` never sees half a file.
2. Treat `DSC01234_1.ARW` after a broken `DSC01234.ARW` as the same shot. Drop the partial, keep the completed file under the original name, and do not rely on the camera's Overwrite setting.
3. Refuse path traversal, confine each user to one folder, and check free space before accepting STOR.
4. Use port 2121 or another high port. Port 21 is privileged.
5. Accept both root and hierarchical layouts. Recommend **Same as in Camera**, because Standard is flat and `DSC` numbers repeat.
6. For FTPES the plain control connection is upgraded to TLS part-way through. `Network.framework` has no simple mid-stream upgrade, so use SwiftNIO with NIOSSL or a similar library. Check this before choosing. Ship plain FTP on a trusted network first, with a clear warning that the password and pictures are not encrypted.
7. Show the exact values to type into the camera, with a very short user name and password.

**macOS permissions.** Listening for and accepting TCP connections is not covered by local-network privacy. Outgoing LAN connections and multicast or broadcast are, from macOS 15. Apple says ad-hoc signing makes that permission unreliable, because there is no stable identity. (**Confirmed**: [TN3179][tn]) So the FTP route avoids the prompt that PTP/IP needs. The Application Firewall can still ask about incoming connections.

**Throughput.** FTP speed on the 7CM2 is **Unknown**. PTP/IP on the same radio measured 10 MB/s through a home access point and 12 to 18 MB/s directly ([shutter-bridge][sbf]). At 10 MB/s (**Inferred**):

| Item | Size | Time |
|---|---|---|
| JPEG as measured there | about 25 MB | 2.5 s |
| ARW as measured there | about 47 MB | 5 s |
| One minute of 9 Mbps proxy | about 68 MB | 7 s |
| One minute of 16 Mbps proxy | about 120 MB | 12 s |

The camera cannot keep up with bursts of RAW, but the queue catches up. Proxies arrive much faster than real time.

**Setting up the camera from the Mac.** Sony's app writes the FTP server settings over Bluetooth. The characteristics are roughly CC21 to CC34 plus CC40, CC61 and CC62, but I found no public payload layout (**Unknown**). A settings file is not an option either: Save/Load FTP Settings is password-protected and opaque. The user must type one server entry by hand, once.

## 3. Wi-Fi: PTP/IP

### 3.1 Three ways in

| Route | Camera setup | Transport | Good for | 7CM2 status |
|---|---|---|---|---|
| A. Smartphone Wi-Fi, switched on over Bluetooth | Paired once. PC Remote Function **off** | Plain PTP/IP at `192.168.122.1:15740` | Whole-card listing and copying | **Confirmed, 7CM2** ([findings][sbf]) |
| B. PC Remote over the camera's own network (Wi-Fi Direct) | PC Remote On, method Wi-Fi Direct | Plain PTP/IP at the same address | Copying, shot events, remote control | Copying and events **Confirmed, 7CM2**. Control not tested |
| C. PC Remote through an access point | PC Remote On, method Wi-Fi Access Point | Port 15740 with Access Authentication off and pairing on. With it on, SSH | Mac stays on its own network | Plain route **Confirmed, 7CM2**. SSH route **Confirmed, other body** |

Routes A and B make the Mac leave its own Wi-Fi, so it loses internet unless it has Ethernet. Reading network names through CoreWLAN also needs Location permission (**Inferred**). Route C is the natural one for a desk.

Menu: MENU → Network → Cnct./PC Remote → PC Remote Function. PC Remote cannot be used while a smartphone is connected. (**Confirmed, 7CM2**: [PC Remote][pcr])

### 3.2 Access Authentication

- Menu: Network Option → Access Authen. Settings and Access Authen. Info. User name up to 16 characters, password 8 to 16, generated at purchase. The information screen shows the fingerprint. With it off, an access-point connection needs pairing. (**Confirmed, 7CM2**: [settings][aa], [information][aai])
- On a real 7CM2 joined to a home network, port 15740 refused connections until Access Authentication was turned off. After that the port was open. (**Confirmed, 7CM2**: [findings][sbf]; the tester did not turn it back on to double-check)
- On the α6700 with it on (**Confirmed, other body**: [alpha2go protocol][a2g]):

| Item | Value |
|---|---|
| Port | TCP 22, OpenSSH 7.9, ECDSA host key |
| Login method | `keyboard-interactive` only. Plain `password` is not offered |
| Tunnel | `direct-tcpip` to the literal name `localhost`, port 15740. `127.0.0.1` is rejected |
| Channels | Two in one SSH session (command and event), plus `localhost:60152` for live view |
| Fingerprint | `SHA256:` base64 form, as shown on the camera. Check it before sending the password |

Whether the 7CM2 matches this exactly is **Unknown**, though it has the same menus. For the Mac, the simplest client is the system `/usr/bin/ssh` with a local forward and an `SSH_ASKPASS` helper. A bundled libssh2 is the alternative. I believe swift-nio-ssh has no keyboard-interactive support, but have not verified it.

### 3.3 Discovery

- The 7CM2 sends SSDP NOTIFY messages to `239.255.255.250:1900` for `urn:schemas-sony-com:service:DigitalImaging:1`. They were heard 0.7 s after joining on its own network, and 1.9 and 4.7 s into a listen at home.
- Its description is at `http://<camera>:64321/dd.xml`, with friendlyName `ILCE-7CM2`.
- It did not answer a unicast M-SEARCH, and it advertises nothing over Bonjour (`_ptp._tcp`).
- It announces itself even when it will refuse a session, so an announcement does not mean ready.

All **Confirmed, 7CM2** ([findings][sbf]). So listen for NOTIFY, and offer a typed address as a fallback. This differs from α6700 notes that use port 8080.

### 3.4 Session set-up

Little-endian throughout.

| Purpose | Sequence | 7CM2 status |
|---|---|---|
| Connect | Init_Command_Request with a stable GUID and friendly name, then Init_Event_Request on a second socket | **Confirmed**. No prompt on its own network, and the GUID survives a power cycle. Over the access point the first acknowledgement took 40 s, so use a long timeout |
| Copy the card | `0x9210` SDIO_OpenSession (1, 1) → `0x9201` (1) → `0x9201` (2) → `0x9202` (0x12C) → `0x9201` (3) → `0x9212` (2, 0, 0) → `0x9212` (2, 1, 0) → wait for StoreAdded `0x4004` | **Confirmed**. Ready in 2 to 3 s |
| Remote control | OpenSession → `0x9201` (1), (2) → `0x9202` (0x12C) → `0x9201` (3) → `0x9209` | Handshake and shot events **Confirmed**. Control **Advertised** |
| Read part of a file | `0x9211` (handle, offset low, offset high, length low, length high) | **Confirmed**. Standard `0x101B` and `0x9219` fail |
| Keep alive | Any small command about every 10 s | **Inferred** from another body's 30 s idle drop |

Traps found on the real body:

- A plain OpenSession answers StoreNotAvailable for the card.
- GetDevicePropValue is never answered and stalls the connection.
- Handles stay the same across sessions, so a copy can resume and later listings can ask only for new files.

On the α6700 the contents-transfer mode (`0x9212`) locks the camera's screen. The newer `0x923B` to `0x923E` calls list and fetch without locking it. The 7CM2 lists those calls too.

**Measured on the 7CM2** ([findings][sbf], iPhone client):

| Item | Result |
|---|---|
| Listing | 11 to 17 ms per item: 391 files in 4.7 s, 741 handles in 9.1 s |
| Thumbnails | 35 to 39 ms each directly, 48 ms through an access point |
| ARW, camera's own network | 11.7 to 18.4 MB/s |
| ARW, home access point | 10.2 MB/s |
| Whole card | 360 ARW, 15.25 GB in 14.6 to 20.1 min |
| USB 2 for comparison | 38 to 42 MB/s |
| Shot event | `0xC201` with handle `0xFFFFC001`, about 0.4 s after capture |

### 3.5 What this body advertises

Decoded from the 7CM2 firmware 2.01 replies in the [fixtures][sbfix]: 81 operations, 48 events, 421 properties and 59 controls. Names come from [sarnau][sar], [alpha2go][a2g] and other clients.

| Need | Codes | 7CM2 | Tested where |
|---|---|---|---|
| Read all or changed properties; set; control | `0x9209`, `0x9251`, `0x9205`, `0x9207` | Advertised | α6700, A7R V |
| Shutter half, full; record | controls `D2C1`, `D2C2`, `D2C8` | Advertised | α6700 |
| Touch focus and tracking; AF area; zoom | `D2E4`, `D2DC`, `D2DD` | Advertised | α6700 (not power zoom) |
| Press any button; turn a dial | `D309`, `D30B` | Advertised | α6700 |
| Recording state; recording time | `D21D`, `D261` | Advertised | |
| Battery; shots left; time left | `D218`, `D249`, `D24A` | Advertised | |
| Shot to host | poll `D215` bit 15, then GetObjectInfo and GetObject on `0xFFFFC001`; `D222` destination; `D268` = 1 for the original size | Advertised. The shot event is **Confirmed** | α6700 |
| Live view | URL in `D278`, HTTP on port 60152 | Advertised | α6700: 1024×680 JPEG, 25 to 30 fps |
| **LUT upload** | `0x921A`, `0x921B`, names from `0x9215`; `D08B` import allowed; `D059` import version | **Advertised** | α6700 |
| **LUT choice and options** | `D03C` base look, `D04D` monitor LUT, `D0C8` slot to edit, `D0C9` LUT input, `D0CA` AE level offset | **Advertised** | |
| Picture profile; Creative Look | `D23F`; `D0FA` to `D102` | Advertised | |
| Clock read and set | `0x9248`, `0x9249` | Advertised | α6700 |
| Card listing without locking the screen | `0x923B` to `0x923E` | Advertised | α6700, A7R V |
| Settings backup and restore | object `0xFFFFC004` | Unknown | α6700 |
| Custom grid upload | `E110` | **Not in the list** | Rejected on α6700 |

The LUT rows are the most valuable result here. A real 7CM2 reports the same LUT import operations that work on the α6700.

**LUT push as it works on the α6700** ([alpha2go][a2g]):

| Step | Operation | Data |
|---|---|---|
| 1 | `0x921A`, parameter `0x20001` | u32 100, u32 0x18, u32 name length with NUL, u32 data offset (0x18 + name length), u32 file size, u32 0, then the name and the `.cube` bytes |
| 2 | `0x921B`, parameter `0x20000` | u32 100, u16 slot 1 to 16 |
| 3 | Wait for event `0xC214` | Result 1 is OK, 4 is busy. Kind `0x20000` is a LUT |
| 4 | Read `0x9215`, type 3 | Slots appear as `User1:<name>`, values `0x101` to `0x110` |

The mode dial must be on **movie**, otherwise the camera answers busy. No operation empties a slot. Uploading replaces its contents, so show the current name and ask first.

**Clock.** `0x9249` takes `YYYYMMDDThhmmss.s`, a standard offset `±hhmm` and a daylight-saving flag. On the α6700 a write of 12:00:00 read back as 12:00:00.1. This has a tenths field, so it is finer than Bluetooth.

### 3.6 Is a client without the SDK realistic?

Yes. [alpha2go][a2g], [alpha6700-ios][a67], [camctl][cam] (macOS, checked on an A7 V) and shutter-bridge all work without it. Sony also publishes a PTP toolkit, [Camera Remote Command][crc], that lists this body and added PTP/IP in 2024. I read that only as a search result, and did not download it because it needs licence acceptance.

Safety rule: guessed parameters to `0x923C` froze an α6700 until it was power-cycled. Send only documented parameter sets, and block the firmware and licence operations (`0x9227`, `0x9228`, `0x9232`) in code.

### 3.7 Network Streaming (firmware 2.00+)

The body can stream on its own (**Confirmed, 7CM2**: [network streaming][ns]):

| Item | Values |
|---|---|
| Protocols | RTMP, RTMPS, SRT (none, AES-128 or AES-256) |
| Video | H.264 or HEVC. RTMP and RTMPS are H.264 only |
| Sizes | 2160p30/25 at 13 to 38 Mbps; 1440p30 at 6 to 38; 1080p60 at 4.5 to 27; 1080p30 at 3 to 18; 720p60 at 2.3 to 13.5 |
| Audio | 48 kHz, 16-bit, 2 channels |
| Recording | Can record to the card at the same time |
| Set-up | Server address and key are registered from Creators' App over Bluetooth. Custom addresses are allowed |
| Blocks | FTP, remote shooting, cloud, phone transfer and menus |

A receiver in Lutty is therefore possible (**Inferred**): a wireless 4K30 input for the Record tab, far better than the 1024×680 live view. RTMP is the easier listener to write; SRT copes better with loss. Latency, and whether the body accepts a LAN address, are **Unknown**. The RTMPS certificate goes on the card as `RTMPcert.pem`.

## 4. Bluetooth LE

### 4.1 What CoreBluetooth on a Mac can do

| Task | Mac | 7CM2 status |
|---|---|---|
| See the camera nearby | Yes, no pairing | **Confirmed, 7CM2** |
| Shutter, AF-ON, C1, record, zoom, focus | Yes, after bonding | **Confirmed, 7CM2** ([alpharemote][ar] lists the body as tested). [A macOS client][sar] ran on an A7R V |
| Read recording and focus status | Yes | **Confirmed, other body** |
| Read firmware, model, status; switch Wi-Fi on; read SSID and password | Yes, after bonding | **Confirmed, 7CM2** ([findings][sbf], iOS CoreBluetooth) |
| Set clock and location | Yes, after bonding | **Confirmed, other body** |
| Turn the body fully on for shooting | No evidence | **Unknown** |

The app needs `NSBluetoothAlwaysUsageDescription`. macOS shows the pairing request itself when an encrypted characteristic is first used. No public API removes a bond, so the user must choose Forget in System Settings. A pairing made by the user's phone does not carry over to the Mac.

### 4.2 Advertising

Company ID `0x012D`. The only advertised service UUID is `1800`, so filter by company ID. (**Confirmed, 7CM2**)

| Bytes | Meaning |
|---|---|
| `2D 01` | Sony |
| `03 00` | Camera |
| `64` | Protocol version |
| `00` | Unknown |
| two ASCII characters, such as `45 31` | Model code |
| `22 <flags> 00` | 80 pairing supported, 40 pairing enabled, 20 location supported, 10 location enabled, 02 remote enabled. 08, 04 and 01 unknown |
| `21 <flags> 00` | 80 wireless power-on enabled, 40 camera on, 20 Wi-Fi handover supported, 10 handover enabled |

Sources: [Hypoxic][hyp], [freemote][free], [furble][furble].

**On the real 7CM2** the advert continues while on, asleep and off, at about 1.0, 2.0 and 1.5 s intervals. The manufacturer data was **the same in all three**. Tag `0x21` read `F0`, including the "camera on" bit. So the advert says "nearby", never "switched on". (**Confirmed, 7CM2**: [findings][sbf])

### 4.3 Services

| Service | UUID | On 7CM2 |
|---|---|---|
| Remote control | `8000FF00-FF00-FFFF-FFFF-FFFFFFFFFFFF` | Present |
| Camera control and status | `8000CC00-CC00-FFFF-FFFF-FFFFFFFFFFFF` | Present, 80 characteristics |
| Location | `8000DD00-DD00-FFFF-FFFF-FFFFFFFFFFFF` | Present |
| Pairing | `8000EE00-EE00-FFFF-FFFF-FFFFFFFFFFFF` | Present |
| Data tunnel | `8000BB00-BB00-FFFF-FFFF-FFFFFFFFFFFF` | Present |

Characteristics are 16-bit UUIDs on the Bluetooth base: `0000XXXX-0000-1000-8000-00805F9B34FB`.

### 4.4 Remote control (FF00)

Write to `FF01` with response. Subscribe to `FF02`.

| Action | Down | Up |
|---|---|---|
| Shutter half | `01 07` | `01 06` |
| Shutter full | `01 09` | `01 08` |
| Record (toggle) | `01 0F` | `01 0E` |
| AF-ON | `01 15` | `01 14` |
| C1 | `01 21` | `01 20` |
| Zoom tele | `02 45 <10–7F>` | `02 44 00` |
| Zoom wide | `02 47 <10–7F>` | `02 46 00` |
| Focus near | `02 6B <00–7F>` | `02 6A 00` |
| Focus far | `02 6D <00–7F>` | `02 6C 00` |

| Notification | Meaning |
|---|---|
| `02 3F 20` / `02 3F 00` | Focus acquired / lost |
| `02 A0 20` / `02 A0 00` | Shutter active / ready |
| `02 D5 20` / `02 D5 00` | Recording started / stopped |

Sources: [freemote][free], [sarnau][sar], [alpharemote][ar], [camctl][cam]. [Greg Leeds][leeds] and [CameraSync][cs] swap the zoom and focus labels. Most implementations agree with the table, but check with the lens on.

Rules:

- A photo is `01 07`, wait for focus or about 3 s, `01 09`, `01 08`, `01 06`. Always send the matching up codes.
- An invalid command returns an error and the camera drops the link ([CameraSync][cs]).
- Record is a toggle. Read the `D5` state first and confirm it afterwards. Never send twice without checking.

Set-up on the 7CM2: MENU → Network → Bluetooth → Bluetooth Rmt Ctrl → On, then pair from the Bluetooth pairing screen. The setting stops the camera from entering power save. (**Confirmed, 7CM2**: [Bluetooth remote][btr])

**Modes that conflict.** Reports disagree:

| Source | Claim |
|---|---|
| [Hypoxic][hyp] | Remote mode disables the CC service and Wi-Fi handover |
| [sarnau][sar], A7R V | A device bonded as a phone gets application error `0x90` on remote commands |
| [shutter-bridge][sbf], real 7CM2 | Status and Wi-Fi switch-on worked **with Bluetooth Rmt Ctrl on** |

So the setting alone does not block the phone services on this body (**Confirmed, 7CM2**). Whether one bond can do both is **Unknown**.

### 4.5 Clock and location

**Clock: `CC13`, 13 bytes.** Source: [CameraSync][cs]. **Unknown on 7CM2.** Confirm through a `CC0E` notification.

| Offset | Value |
|---|---|
| 0–2 | `0C 00 00` |
| 3–4 | Year, big-endian, **local** time |
| 5–9 | Month, day, hour, minute, second |
| 10 | Daylight saving, 0 or 1 |
| 11 | Zone hours, signed |
| 12 | Zone minutes |

**Location: `DD00`.** Sources: [SonyGpsApp][gps], [alphaloc][al], [furble][furble], [CameraSync][cs].

| Characteristic | Use |
|---|---|
| `DD01` notify | `03 01 02 00` disabled by the camera, `03 01 03 01` available |
| `DD30` | Lock: 01 / 00 |
| `DD31` | Enable: 01 / 00 |
| `DD32`, `DD33` | Auto time correction, auto area adjustment |
| `DD21` read | Byte 4 and `0x02`: time zone fields supported |
| `DD11` write | The payload below |

Order: subscribe `DD01` → `DD30` = 01 → `DD31` = 01 → read `DD32`, `DD33`, `DD21` → write `DD11` every 5 to 30 s → on leaving `DD31` = 00, `DD30` = 00. ATT error `0x9D` here means linking is off on the camera. `0x9F` means another device holds the lock.

`DD11` is big-endian, 95 bytes with a time zone or 91 without:

| Offset | Value |
|---|---|
| 0–1 | `00 5D` or `00 59` |
| 2–4 | `08 02 FC` |
| 5 | `03` with zone, `00` without |
| 6–10 | `00 00 10 10 10` |
| 11–14 | Latitude × 10⁷, int32 |
| 15–18 | Longitude × 10⁷, int32 |
| 19–25 | **UTC** year (2), month, day, hour, minute, second |
| 26–90 | Zero |
| 91–92 | Zone offset in minutes |
| 93–94 | Daylight saving in minutes |

Check that `maximumWriteValueLength` is at least 95. The 7CM2 has menu items for Auto Time Correction and Auto Area Adjustment, takes location from one device at a time, stores 15 pairings and connects to 2 at once. (**Confirmed, 7CM2**: [help guide][help])

Both packets have whole seconds, so expect about ±1 s even if sent on the second boundary (**Inferred**). That is good for sorting and geotagging, not for syncing sound.

### 4.6 Status and Wi-Fi switch-on (CC00)

| Characteristic | Content | 7CM2 |
|---|---|---|
| `CC06`, `CC07` | SSID and password, 3-byte header each | **Confirmed**. ATT `0x9D` while Wi-Fi is off |
| `CC08` write `01` | Wi-Fi on | **Confirmed** |
| `CC09` | Status records: length, tag (2 bytes), value | **Confirmed**, table below |
| `CC0A`, `CC0B`, `CC0C` | Firmware, model, BSSID | **Confirmed** |
| `CC0F`, `CC10` | Card space and shots left; battery and power source | Present. Layout from other bodies |
| `CC21`–`CC34`, `CC40`, `CC61`, `CC62` | FTP settings and switch | Payload **Unknown** |
| `CC72`–`CC77` | Push an access point's name, password, security, IP | Payload **Unknown** |

| `CC09` tag | Meaning |
|---|---|
| 1 | Wi-Fi: 0 off, 1 launching, 2 up, 3 closing. All four seen on the 7CM2 |
| 2, 3 | Image transfer available, remote control available |
| 5 | Time set |
| 7, 8, 9 | Live streaming, **movie recording**, streaming mode |
| 10 | Background transfer available |
| 4, 6 | Unknown |

**Recipe, Confirmed on a 7CM2** ([findings][sbf], [pull request 37][sb37]):

1. Camera: Bluetooth on, paired from MENU → Network → Bluetooth → Pairing, PC Remote Function **off**.
2. Connect and subscribe to `CC09`, `CC10`, `CC0F`, `CC03` and `CC0E`. **Without these the Wi-Fi drops again after about 2 s.**
3. Write `01` to `CC08`. Status 2 arrives in 0.8 to 2.5 s. The camera's screen shows nothing.
4. Read `CC06` and `CC07`, join the network, connect to `192.168.122.1:15740`.
5. Join within **50 s**. With nobody joined, the camera switches Wi-Fi off 50.0 s after status 2 (seven runs out of seven).
6. After the client leaves, Wi-Fi usually stops about 50 s later.

First image arrived 25 to 36 s after the start, and most of that was joining the network.

**From "off".** Cnct. while Power OFF lets the camera accept Bluetooth, and lets a phone browse and copy, while switched off. Turning the camera on ends that connection. (**Confirmed, 7CM2**: [help page][off]) So copying a card from a camera that is off in its bag may work from the Mac (**Inferred**). It costs battery.

### 4.7 The BB00 tunnel

[sarnau][sar] describes a framed tunnel, read out of Sony's app and **not verified**. It carries streaming address, key, size, bit rate, codec and encryption, and has separate record start and stop commands. It would let the Mac configure network streaming without Creators' App. Its status on the 7CM2 beyond being present is **Unknown**.

## 5. Cloud and phone apps

| Item | Finding |
|---|---|
| Creators' Cloud upload | Direct from the 7CM2 with 2.00+. Needs a Sony account linked through Creators' App. New images upload **at the next power-on and connection**, not as they are taken. **Confirmed, 7CM2** ([cloud][cloud]) |
| Public API | None found for Creators' Cloud. **Unknown** whether partners have one |
| Ci Media Cloud | A separate professional Sony service with a REST API |
| Diverting uploads to the Mac | Not a legitimate route. The service certificate is encrypted and supplied by Sony |
| LUT management | Creators' App can hold LUTs in the cloud and import them to some cameras ([guide][calut]). 7CM2 support **Unknown** |
| Practical Mac route | Watch the folder of any desktop sync the user already has. FTP is better in every way |

## 6. On the camera itself

### 6.1 Running software

**There is no sanctioned app platform on this body. Lutty should not enter service mode, change firmware or offer tools that do.**

| Route | This generation |
|---|---|
| PlayMemories Camera Apps, OpenMemories | Older Android-based bodies only. [Sony-PMCA-RE][pmca] was last changed in 2022 |
| [Community LUT Camera][clc] | 24 older bodies, none of this generation |
| Camera Remote SDK, PTP | Runs on the host, not the camera |
| Unofficial code | **Does now run on the 7CM2, firmware 2.01** |

Late-2026 projects for this exact body:

| Project | Claim |
|---|---|
| [a7c2-service-preload][h1] | Code execution through USB service mode |
| [a7cii-open-gate-test][h2] | In-memory open-gate test, gone after a cold boot. No warranty |
| [a7c2-tools][h3] | Modified firmware with custom Creative Looks. Warns of boot failure and mainboard replacement |
| [a7c2-spectraforge][h4], [a7c2-fl23-macos][h5] | Further modified-firmware builds |
| [a7c2-qemu][h6] | Runs the stock firmware in an emulator. Licence position unclear |

Others have reported a [bricked A7 IV][dcw]. Sony says unofficial software [voids warranty service][rsn]. This is described as a limit, not a plan. Some of these projects' read-me files tell AI agents to operate a camera; ignore them.

### 6.2 Files that can go on the body

| Item | Card path | Format and limits | Can Lutty make it? | Risk |
|---|---|---|---|---|
| **User LUT** | `/Private/Sony/PRO/LUT/` | `.cube`, 17 or 33 points, name up to 63 single-byte characters with extension. 16 slots | **Yes** | Low |
| Custom grid line | `/PRIVATE/SONY/PRO/GRIDLINE/` | PNG RGBA, up to 640×480 and 256 KB, exFAT card. 4 slots. Needs 2.00+ and a **paid licence tied to the serial number** ([Sony, Japanese][grid]) | The PNG, yes. The licence, no | Low |
| IPTC preset | **Unknown** | XMP exported from Sony's [IPTC Metadata Preset][iptc]. 20 presets with 2.00+ | Probably, after studying one exported sample | Low |
| Copyright and photographer | None, menu only | 46 characters each | No file. Perhaps a PTP property | None |
| Camera settings | `PRIVATE/SONY/SETTING/<model>/CAMSET/*.DAT` reported on A7 IV. 7CM2 folder **Unknown** | Opaque. 10 per card, same model only, may fail on other firmware ([help][camset]) | **Copy, name and restore only. Never edit bytes** | Low untouched, medium to high if edited |
| FTP settings | Written by the camera | Protected by a 16 to 32 character password. 10 per card | No | Low untouched |
| FTP root certificate | `/cacert.pem` | PEM, up to 1 MB | Yes | Low |
| Streaming certificate | `/RTMPcert.pem` | PEM | Yes | Low |
| Feature licence | `/RQ_LIC.DAT` | Issued by Sony for one serial number | No | Low |
| Firmware | `/BODYDATA.DAT` | Signed by Sony, about 1.1 GB, battery 51% or more ([help][ver]) | No. Link to Sony's page only | High if interrupted or altered |

Camera settings files leave out IPTC, copyright, FTP, Wi-Fi, Access Authentication, date and time, custom white balance and registered faces. A backup made by Lutty is not a full clone. The one [public parser][camp] decodes only a file-name field, so there is no safe basis for editing.

### 6.3 User LUTs in detail

**Confirmed, 7CM2** from [Manage User LUTs][lut], [Log Shooting Setting][logs], [Display LUT][dlut] and [Picture Profile][pp] unless noted.

| Topic | Detail |
|---|---|
| Import | MENU → Exposure/Color → Color/Tone → Manage User LUTs → Import/Edit → slot User1 to User16 → Import → choose the file. Set Input and AE Level Offset for the same slot |
| Input | **S-Gamut3.Cine/S-Log3** or **S-Gamut3/S-Log3**. The user picks it for each slot; Sony supports no other input ([Sony LUT notes][lutn]) |
| AE Level Offset | 0 to 2 EV |
| Card type | SD and SDHC show short 8.3 names. Use SDXC |
| Output | Display-referred, Rec.709 style, like the built-in s709 and 709(800%) (**Inferred**) |
| Menu for log | Log Shooting Setting → On (Flexible ISO), choose the gamut, Embed LUT File |
| Embed LUT File | Stores the LUT with the clip. Locked to Off on SD and SDHC, so it needs SDXC |
| Monitoring | Display LUT shows the look during **movie** shooting and playback, while log is recorded. It can go on a custom key. It is not documented for stills |
| **Baking in** | Picture profiles PPLUT1 to PPLUT4 record the look into the movie through Base Look. Movies only. Not with Log Shooting on |
| Slot removal | By menu, one slot or all 16 |

Export rules for Lutty:

1. 33 points by default, 17 as an option. Sony's guide gives no other size.
2. Keep each file under 1 MB. On the FX5, larger 33-point files are [rejected][fx5]. The 7CM2 limit is **Unknown**. 35,937 rows of three 6-decimal values take about 970 KB, so use 5 decimals (about 860 KB).
3. Red changes fastest, plain ASCII, `LUT_3D_SIZE 33`, default 0 to 1 domain. Leave out optional headers until tested. Tolerance of `TITLE`, `DOMAIN_MIN` and comments is **Unknown**.
4. Names with only `A–Z a–z 0–9 _ -`, unique in the first 8 characters, with a short ID such as `LT4F2A_WarmStreet.cube` that ties the slot back to the Lutty look.
5. **Bake only what a 3D LUT can hold.** Grain, halation, local masks, sharpening, denoise and any adaptive step must be left out. Tell the user which parts of the look are missing on the camera.
6. The range is **Unknown**: whether the camera feeds full-range or legal-range code values. Settle it with an identity and a ramp LUT.
7. Write new files only. Never delete what is in the LUT folder.

In the repo, `Sources/LuttyCore/StyleLUT.swift` parses cubes and `StyleCLF.swift` samples process lists into a table. I found **no `.cube` writer** in `Sources`, so that is the first piece to build. Re-check before planning. `Grade.swift` already has both Sony log gamuts.

### 6.4 Names that help matching

| Item | Setting |
|---|---|
| Still prefix | 3 characters |
| Folder name | 5 characters, or a date form |
| Movie name | `C0001`, or Title, Date + Title, Title + Date. Title up to 37 characters. Standard only on SDHC |

**Confirmed, 7CM2**: [stills][fs], [movies][fm].

## 7. Best combinations, ranked

Score is workflow value (1 to 5) times feasibility (1 to 5).

| Rank | Combination | Value | Feasibility | Score |
|---|---|---|---|---|
| 1 | Look round trip, by card | 5 | 5 | 25 |
| 2 | Lutty as the camera's FTP server | 5 | 4 | 20 |
| 3 | Bluetooth record and shutter trigger | 4 | 4 | 16 |
| 4 | Wireless card pull, started over Bluetooth | 4 | 4 | 16 |
| 5 | Look push and tethering over Wi-Fi | 5 | 3 | 15 |
| 6 | Clock and location from the Mac | 3 | 4 | 12 |
| 7 | Camera as a wireless 4K30 source | 4 | 2 | 8 |
| 8 | Settings library, IPTC presets, grids | 2 | 3 | 6 |

### 1. Look round trip

1. Build a look in Lutty on an S-Log3 or ARW frame.
2. **Send to Camera** checks it, lists what a LUT cannot carry, and writes a 33-point cube to the card. Lutty keeps a record of the look, its version and the cube's hash.
3. The user imports it to a slot, shoots log with Display LUT on and Embed LUT File on.
4. On import, Lutty matches by embedded LUT or clip metadata, then by movie title or an import rule, and applies the **full** look, including the parts the LUT could not carry. The clip stays log and editable.

The metadata report must say how the embedded LUT appears in the file. Combination 5 removes the card step once the Wi-Fi push is proven.

### 2. Lutty as the FTP server

- Stills land already graded in the watched folder, culled and ready while the user is still shooting.
- **Proxy first:** the 10-bit HEVC proxy arrives within seconds of a clip ending. The user grades it, and Lutty relinks to the original when the card is copied.
- On camera, Protect Only or Only Shot Mark turns a button press into "send this one to the Mac".
- It uses only documented camera features and needs no Bluetooth, SDK or local-network prompt.

First milestone: plain FTP on port 2121 with full command logging.

### 3. Bluetooth trigger with Lutty's own recording

Start the camera when Lutty starts recording, and wait for `02 D5 20` before showing "both rolling". Bluetooth timing is not frame-accurate, so line the files up afterwards by sound. Refuse to toggle if the state is unknown.

Beyond video: an interval timer, voice or shortcut trigger, and C1 mapped by the user to anything the camera allows.

### 4. Wireless card pull

When the camera is near, Lutty wakes its Wi-Fi, joins, copies only new files with resume and checksums, then lets it switch off. Best on a Mac with Ethernet, because the Wi-Fi leaves the home network. It is about 40% of USB speed. At a desk, FTP or PC Remote through the access point avoids the network switch.

### 5. Look push and tethering over Wi-Fi

- Push a changed look to a slot, choose it with the base look property, and see it on the camera seconds later. Iterating on a look with the camera in hand would be the most distinctive feature here.
- Live view graded with the *full* look, not only the LUT.
- Shot to host through `0xFFFFC001`, straight into the grade.

One hour with the camera decides this one, because the operations are advertised but untested. Live view is only about 1024×680, so it suits framing and look, not focus.

### 6. Clock and location

Bluetooth `CC13` or `DD11`, or PTP `0x9249` for finer time. Use it to warn "your camera is 47 s slow" before a multi-camera shoot. Lutty can also fix time and place after import, from the measured offset, with no camera write at all.

### 7. Wireless 4K30 source

Highest novelty, most work: an RTMP or SRT listener, demuxing and decoding, plus a one-off set-up in Creators' App.

### Modes that cannot run together

| In use | Blocks |
|---|---|
| Network Streaming | FTP, remote shooting, cloud, phone transfer, menus |
| PC Remote Function on | Bluetooth Wi-Fi switch-on, and Creators' App |
| Smartphone connected | PC Remote |
| Transfer & Tagging set-up over Bluetooth | Not available while Creators' App location linking is on |
| Location linking | Only one device at a time |
| Contents-transfer mode (`0x9212`) | The camera's own screen (α6700) |

Let the user pick one activity (deliver, tether, copy, stream), and have Lutty say which camera setting to change.

## 8. Hard limits

- No sanctioned code on the camera, and no remote firmware or licence work.
- No public Creators' Cloud API.
- FTP settings cannot be generated as a file. The Bluetooth format is not public.
- Settings files are opaque. Restore whole, never edit.
- A LUT holds colour only.
- The Bluetooth advert cannot tell on from off.
- Wi-Fi tops out near 10 to 18 MB/s, against 38 to 42 MB/s for USB 2.
- Ad-hoc signing makes macOS's local-network permission unreliable for PTP/IP. A stable Apple-issued identity fixes it. FTP does not need the permission.

## 9. Only the physical camera can settle

Ordered by how much each answer unlocks.

| # | Question | Test |
|---|---|---|
| 1 | Does `0x921A`/`0x921B` LUT upload work? | Movie mode, an unused slot, a neutral cube. Watch `0xC214` and `0x9215` |
| 2 | Which FTP verbs, order, temporary names and folder creation? | Logging server, plain, passive then active |
| 3 | LUT range, header tolerance and size limit | Identity cube, ramp cube, files of 0.8, 1.0 and 1.3 MB, with and without `TITLE` |
| 4 | Where is the embedded LUT in a clip, and is the look name kept? | One SDXC clip with Embed LUT File on |
| 5 | FTP throughput, and queue behaviour after a dropout | 50 ARW and one proxy; switch the access point off mid-file |
| 6 | Does FTPES accept a self-made CA? | `cacert.pem`, strict certificate setting |
| 7 | Can one Bluetooth bond do both remote control and status or location? | Bond once with Bluetooth Rmt Ctrl on, then try `FF01`, `CC09`, `DD11` |
| 8 | Delay and spread from record write to `D5` and to the first frame | 20 starts with a flash and clap |
| 9 | Do `CC13`, `DD11` and `0x9249` set the clock, and how precisely? | Film a clock before and after |
| 10 | SSH version, login methods and tunnel target with Access Authentication on | Route C |
| 11 | Live view, property writes, shot to host, `0x923B` to `0x923E` | Read-only calls first |
| 12 | Does switch-on over Bluetooth and copying work with the camera off? | Cnct. while Power OFF on |
| 13 | Does Network Streaming accept a LAN address, and with what delay? | Test receiver, camera filming a timer |
| 14 | `CAMSET` folder name, and the card path of IPTC presets | Save once on the camera, look at the card |
| 15 | Zoom and focus codes the right way round | Power-zoom lens |

Safe order: files and FTP first, then Bluetooth, then read-only PTP, then the LUT write. Back up the camera settings to a card before any write.

## 10. Sources not fully read

- Camera Remote Command and Sony's support articles 00254005 and 00253964: search snippets only.
- A [forum report][fm1938] of about 950 Mbit/s FTP from an α1 over wired LAN could not be opened, so it is not used above.
- The FTPS suite list is Sony's general page, not a 7CM2 page.
- Third-party code licences vary. shutter-bridge has none that I found. Check each licence before reusing any code.

[sb]: https://github.com/UbiquitousBear/shutter-bridge
[sbf]: https://github.com/UbiquitousBear/shutter-bridge/blob/main/docs/spike-findings.md
[sbfix]: https://github.com/UbiquitousBear/shutter-bridge/tree/main/Fixtures/a7c2
[sb37]: https://github.com/UbiquitousBear/shutter-bridge/pull/37
[fw]: https://support.d-imaging.sony.co.jp/www/cscs/firm/?mdl=ILCE-7CM2
[spec]: https://helpguide.sony.net/ilc/2360/v1/en/contents/231h_specifications_ilc2360.html
[help]: https://helpguide.sony.net/ilc/2360/v1/en/index.html
[ftp]: https://helpguide.sony.net/di/ftp_2360/v1/en/index.html
[ftps]: https://helpguide.sony.net/di/sftp/v1/en/contents/02_FTPS_function.html
[proxy]: https://helpguide.sony.net/ilc/2360/v1/en/contents/0412M_proxy_rec.html
[cert]: https://helpguide.sony.net/ilc/2360/v1/en/contents/0706L_import_root_certificate.html
[epvuc]: https://github.com/epvuc/sonyalpha-ftp
[tt]: https://support.d-imaging.sony.co.jp/app/transfer/en/instruction/21_ftp.php
[sps]: https://github.com/lvrzhn/sony-photos-sync
[afr]: https://github.com/hide4849/Alpha-FTP-Receiver
[ruz]: https://ruzickap.github.io/posts/ftp-and-sony-camera
[tn]: https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy
[pcr]: https://helpguide.sony.net/ilc/2360/v1/en/contents/0903_pc_remote_function.html
[aa]: https://helpguide.sony.net/ilc/2360/v1/en/contents/221h_access_authentication_settings.html
[aai]: https://helpguide.sony.net/ilc/2360/v1/en/contents/221h_access_authentication_information.html
[a2g]: https://github.com/Knallli/alpha2go/blob/main/docs/protocol.md
[sar]: https://github.com/sarnau/sony-camera-protocol
[a67]: https://github.com/class-undefined/alpha6700-ios
[cam]: https://github.com/jackulau/camctl
[crc]: https://support.d-imaging.sony.co.jp/app/cameraremotecommand/en/index.html
[ns]: https://helpguide.sony.net/ilc/2360/v1/en/contents/221h_network_streaming.html
[ar]: https://github.com/Staacks/alpharemote
[hyp]: https://gethypoxic.com/blogs/technical/sony-camera-ble-control-protocol-di-remote-control
[free]: https://github.com/coral/freemote
[furble]: https://github.com/gkoh/furble
[leeds]: https://gregleeds.com/reverse-engineering-sony-camera-bluetooth/
[cs]: https://github.com/rock3r/CameraSync/tree/master/docs/sony
[gps]: https://github.com/Asdoos/SonyGpsApp
[al]: https://github.com/finfinack/alphaloc
[btr]: https://helpguide.sony.net/ilc/2360/v1/en/contents/0706_bluetooth_remote.html
[off]: https://helpguide.sony.net/ilc/2360/v1/en/contents/0703_connect_while_power_off.html
[cloud]: https://helpguide.sony.net/ilc/2360/v1/en/contents/221h_cloud_connection.html
[calut]: https://creatorscloud.sony.net/caguide/lut_import_en.html
[pmca]: https://github.com/ma1co/Sony-PMCA-RE
[clc]: https://github.com/EnglandLobster/sony-lut-camera
[h1]: https://github.com/YuuLuo/a7c2-service-preload
[h2]: https://github.com/ArcaneLantern/a7cii-open-gate-test
[h3]: https://github.com/QAQLeonard/a7c2-tools
[h4]: https://github.com/nanguoopxiao/a7c2-spectraforge
[h5]: https://github.com/MDHan/a7c2-fl23-macos
[h6]: https://github.com/chocotan/a7c2-qemu
[dcw]: https://www.digitalcameraworld.com/cameras/mirrorless-cameras/videographer-hacks-sony-a7-iv-to-add-this-feature-i-found-a-path-traversal-bug-allowing-me-to-get-the-fully-decrypted-firmware
[rsn]: https://www.redsharknews.com/sony-open-gate-hack-ai-camera-firmware
[grid]: https://www.sony.jp/camera-biz/custom-grid-line/
[iptc]: https://support.d-imaging.sony.co.jp/app/iptc/en/instruction/
[camset]: https://helpguide.sony.net/ilc/2360/v1/en/contents/0601_save_load_settings.html
[ver]: https://helpguide.sony.net/ilc/2360/v1/en/contents/202h_version.html
[camp]: https://github.com/raleighlittles/Sony-Camset-File-Parser
[lut]: https://helpguide.sony.net/ilc/2360/v1/en/contents/211h_manage_lut.html
[logs]: https://helpguide.sony.net/ilc/2360/v1/en/contents/211h_log_shoot_setting.html
[dlut]: https://helpguide.sony.net/ilc/2360/v1/en/contents/211h_display_lut.html
[pp]: https://helpguide.sony.net/ilc/2360/v1/en/contents/0412D_picture_profile.html
[lutn]: https://helpguide.sony.net/di/pp/v1/en/contents/TP1000756721.html
[fx5]: https://helpguide.sony.net/ilc/2630/v1/en/contents/look_import.html
[fs]: https://helpguide.sony.net/ilc/2360/v1/en/contents/0601_file_folder_settings.html
[fm]: https://helpguide.sony.net/ilc/2360/v1/en/contents/0601_file_settings_mov.html
[fm1938]: https://www.fredmiranda.com/forum/topic/1938626
