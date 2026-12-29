# Mouse and keyboard on two Macs

Does what Apple Universal Control and Logitech Flow do: push the pointer off the edge of the
screen and the mouse and keyboard act on the other Mac. What you copied goes along. Goatd runs on both. No screen is shared.

## Set up

1. Open Goatd on both Macs, on the same network. Go to **Mouse & keyboard** and turn sharing on.
2. Allow Accessibility and Local Network when macOS asks, on both.
3. Click **Discover** on one Mac, pick the other Mac from the list, verify the 6-digit number matches on both screens, and click **Approve** on both Macs. They connect automatically.
4. On one Mac, choose where the other one is. The other follows.

⌃⌥⌘M also switches, and brings the mouse back at any time.

## How it works

- `InputSession` (core) holds every rule: when to cross, which keys belong to which Mac, what to do
  when the connection ends. It has no side effects, so `GoatdCoreChecks` covers it.
- `PairingSession` (core) runs the mutual-approval pairing handshake: ephemeral X25519 key
  agreement with commit-before-reveal, a 6-digit verification number bound to the full transcript,
  and mutual confirmation tags before deriving the shared pairing secret.
- `PeerDiscovery` advertises and browses `_goatd-pair._tcp` with Bonjour so nearby Macs appear
  when you click **Discover**.
- `InputCapture` takes events from this Mac, `InputPlayer` performs them on the other.
- `PeerLink` finds the paired Mac with Bonjour (`_goatd-input._tcp`). The derived pairing secret is
  the key of the TLS connection, so a Mac without it cannot connect.
- The pairing secret is stored in the login keychain and never in the preferences file.
- `ClipboardCarrier` reads the clipboard when the mouse leaves a Mac, not with every copy, so the
  other Mac only gets what you may paste there. It carries text, formatted text, links, pictures
  and PDF, up to 32 MB. `ClipSender` sends it in small parts so the mouse stays smooth meanwhile.
- The mouse comes back within about 2 seconds if the other Mac stops answering.

## Learned from Deskflow

These problems showed up with Deskflow between two Macs. Goatd handles them from the start:

- **The Dock keeps the pointer visible and stays magnified** when the pointer leaves across it. The
  pointer waits in the middle of the screen under a clear window (`PointerShield`).
- **Moving the pointer there adds a jump to the next movement**, which can bounce it straight back.
  `InputCapture.hold` takes that jump out.
- **Undocking left the mouse on the other Mac** with nothing on this one that showed it.
  Any change of screens now brings it back.
- **macOS 27 ignores some clicks and drags without an event number.** `InputPlayer` numbers them.
- **A Mac may refuse incoming connections.** The second Mac also calls if the first cannot get
  through.

Deskflow is GPL. Only the facts were used here, none of its code.

## Limits

- Not carried over: copied or dragged files, what a password manager marks as secret, and trackpad
  gestures such as pinch and swipe. Scrolling works.
- While an app on the Mac with the keyboard protects a password field, macOS hides typing from
  Goatd. Goatd says so, and the keys stay on that Mac.
- If macOS asks before an app reads the clipboard, set Goatd to Allow. Until then it only receives.
- Goatd uses the first other Mac that has the same code. It does not chain three.
