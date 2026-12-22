Run `bash mikshat/tests/prayer-times/run.sh` with a Swift compiler on PATH.
The runner uses an isolated writable module cache and requires Foundation only;
UIKit integration tests live in `iphone/Maps/Tests/UI/PrayerTimes`.

The Riyadh fixture is an independent reference from AlAdhan v1 timings for
15 January 2026, latitude 24.7136, longitude 46.6753, method 4, school 0.
The tolerance is three minutes to accommodate rounding and differing solar
conventions. Tests run offline; the calculator and app never call AlAdhan.

Calculations use the device time zone (displayed in the Qibla panel), standard
single-shadow Asr and a sea-level horizon. Umm al-Qura uses an 18.5 degree Fajr
and Isha 90 minutes after Maghrib, or 120 minutes in the Umm al-Qura calendar's
Ramadan. Alternative methods change twilight angles. Missing polar solar
events remain unavailable. These are calculated prayer times, not iqama times.

Weather-policy cases verify that an expired current observation cannot replace
the downloaded forecast hour, that uncovered hours stay unavailable, and that
the arrow points toward the meteorological wind origin relative to the actual
map bearing without RTL mirroring or a 180 degree reversal.
