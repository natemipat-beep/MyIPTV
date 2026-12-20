# MyIPTV for Apple TV

A personal Xtream Codes player for tvOS: live channels by category, favorites,
recently watched, and channel zapping with the remote.

## Build it (no Mac needed)

1. On github.com, create a new **public** repository named `MyIPTV`
   (public repos get free Mac build time). Don't add a README.
2. Click **uploading an existing file**, then drag in **everything** from this
   folder, including the hidden `.github` folder.
   - Tip: in Windows Explorer, turn on *View → Show → Hidden items* first,
     or GitHub won't see `.github`.
3. Click **Commit changes**. The build starts automatically.
4. Open the **Actions** tab. After about 5–10 minutes the run turns green.
5. Click the run, scroll to **Artifacts**, and download **MyIPTV_tvOS**.
   Unzip it — inside is `MyIPTV_tvOS.ipa`.

If the run turns red, open it, click the failed step, and copy the last
lines of the log.

## Install it

Same as Moonfin: open atvloadly → click your Apple TV → choose
`MyIPTV_tvOS.ipa` → Install.

## Using it

- **First launch:** enter your provider's server address (for example
  `http://provider.com:8080`), username and password.
- **Live TV:** pick a category on the left, then a channel.
- **Favorites:** press and hold a channel card → *Add to Favorites*.
- **In the player:** up/down = change channel, left/right or click = show
  channel info, Play/Pause = pause, Back/Menu = close.
- **Settings:** account info, log out, and a list of recent errors.

## Privacy

Your login details stay on the Apple TV. They are never in this code or on GitHub.
