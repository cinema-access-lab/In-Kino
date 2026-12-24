# Shared fingerprint test files

The fingerprint code exists three times: in Python (`shared/fingerprint_lab.py`), Java (the
Android app), and Swift (the iPhone app). All three are tested against these files and must find
exactly the same landmarks.

| File | Contents |
| --- | --- |
| `film.csref` | Fingerprint of a generated 60-second soundtrack |
| `*.s16` | Eight-second excerpts as a phone might hear them: raw 16-bit little-endian mono PCM |
| `*.landmarks.csv` | The landmarks each excerpt must produce, in order |
| `matches.csv` | Sample rate of each excerpt and the match it must produce |

The soundtrack is made of random tone bursts (`SyntheticSoundtrack.java`), so there is no
third-party audio here. The files were made with the Java code; `other-film-11025` comes from a
different generated soundtrack and must not match.

A change that alters these results changes the fingerprint format: phones could no longer
recognize films that are already published.
