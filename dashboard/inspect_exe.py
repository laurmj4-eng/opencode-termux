import re

exe_path = r'C:\Users\emili\AppData\Roaming\npm\node_modules\opencode-ai\bin\opencode.exe'
with open(exe_path, 'rb') as f:
    data = f.read()

print("File size:", len(data))

# Search for x- or opencode headers
for pattern in [rb'x-opencode-[a-zA-Z\-]+', rb'opencode/[0-9\.]+', rb'https://opencode\.ai[^\x00\"\s]+']:
    matches = set(re.findall(pattern, data))
    print(f"Matches for {pattern}:", [m.decode('utf-8', errors='ignore') for m in matches][:10])
