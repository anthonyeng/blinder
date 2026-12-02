"""The family panel: what the family website shows about the person they look after, beyond the
live video and the danger alerts. The phone reports its status and location
(api/routes/device.py); the website reads them, manages places, sends messages and asks for the
daily summary (api/routes/family_panel.py). Tables: migration 0005.

- geofence.py   left / arrived alerts from the location fixes (with hysteresis)
- status.py     the phone's status, "phone offline" / "phone back" / "low battery"
- summary.py    the Claude-written "<Name>'s day"
- jobs.py       the background loop in the API process and the retention sweep
"""
