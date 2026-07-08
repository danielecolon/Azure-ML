from datetime import datetime
from zoneinfo import ZoneInfo

now = datetime.now(ZoneInfo("America/New_York"))

time_text = now.strftime("%I:%M%p %Z").lstrip("0")

print(f"Hello, today is {now.strftime('%A')} and the current time is {time_text}.")