# JARVIS 1.3.4 — Test Report

Date: 12 December 2026. Build: `1.3.4+18`.

This report lists only what was checked. A phone was not available during this
build. An Android device test needs a real phone.

## What changed in this round

| Area | Change |
| --- | --- |
| Gemini reliability | No silent provider switch. When the backup answers, JARVIS says so and gives the reason. |
| Key safety | API keys are removed from every error message, spoken reply and log line. |
| Speed | No second chat request after a failed stream. The stream retries once, then the backup. A stuck request fails in 30 s, an agent step in 20 s. |
| Health check | Settings has **Test connection now**. It sends one real request and shows the latency, the model and the exact error. |
| Voice | One male voice is picked for every profile. The same sentence is not spoken twice in a row. |

## Test results

Legend: **PASS** tested and working, **PARTIAL** works with limits,
**FAIL** not working, **NOT TESTED** needs a phone or a key.

| # | Test | Result | Note |
| --- | --- | --- | --- |
| 1 | Project analyzes with no issues (`flutter analyze`) | PASS | "No issues found!" |
| 2 | Unit tests (`flutter test`) | PASS | 186 tests passed |
| 3 | API key hidden in error text | PASS | Unit tests cover Google, OpenRouter and `key=` forms |
| 4 | Error text for 401, 404, 429, 503, network | PASS | Unit tests |
| 5 | Missing key gives an error, not a fake answer | PASS | Unit test |
| 6 | Newest Gemini model choice from the key's model list | PASS | Unit tests |
| 7 | Gemini answers a real chat (`Test connection now`) | NOT TESTED | Needs a Gemini key and a phone |
| 8 | Streaming reply appears word by word | NOT TESTED | Needs a phone |
| 9 | Backup provider is reported, not hidden | PARTIAL | Code path checked by reading only; needs two keys to run |
| 10 | One male TTS voice, no double speech | PARTIAL | Voice picker coded; sound not heard here |
| 11 | Hindi / English / Hinglish speech input | NOT TESTED | Needs a phone microphone |
| 12 | Cab flow types the drop location | NOT TESTED | Unit tests cover field choice; app screens need a phone |
| 13 | Food, travel, shopping search typing | NOT TESTED | Unit tests cover the parser and search field choice |
| 14 | Open app by voice | NOT TESTED | Needs a phone |
| 15 | Volume, brightness, torch, alarm | PARTIAL | Coded with Android intents; needs a phone |
| 16 | Wi-Fi and Bluetooth settings pages | PARTIAL | Opens the Android settings page; Android does not let an app toggle them silently |
| 17 | Memory across turns | PARTIAL | Local storage coded; long-term behaviour not measured on a phone |
| 18 | Error recovery (no network, key rejected) | PARTIAL | Clear messages are coded; recovery itself needs a phone |
| 19 | Reply speed | NOT TESTED | No measurement possible without a phone and a key |

## Honest limits

- An answer cannot be verified without a network and a valid key. JARVIS says so
  instead of inventing a reply.
- Android stops background microphone use on many phones when the screen is off.
  The always-on microphone runs only while the app is alive.
- Payments, final bookings, OTP, CAPTCHA and sending money are never done by
  JARVIS. It prepares the screen and you make the final tap.
- Some Clock apps ignore the "skip screen" flag and still show the alarm screen.
- Shizuku actions need the Shizuku app installed, running and permitted.

## How to run these tests on a phone

1. Install the APK from the latest release.
2. Settings → AI Intelligence Engine → paste the Gemini key → **Save keys and test**.
3. Tap **Test connection now**. You must see a latency and a reply of `OK`.
   If not, the message says the exact reason.
4. Turn off mobile data and ask a question. JARVIS must say the network failed,
   not a made-up answer.
5. Ask: "Open WhatsApp", "Call Amit", "Set an alarm for 6 30", "Book a cab to
   the airport", "Order two pizzas". Check each real result on the screen.
