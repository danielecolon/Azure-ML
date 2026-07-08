from datetime import datetime

now = datetime.now()

print(f"Hello, today is {now.strftime('%A')} and the current time is {now.strftime('%H:%M:%S')}.")