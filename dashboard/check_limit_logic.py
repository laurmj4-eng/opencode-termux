with open(r'C:\Users\emili\AppData\Roaming\npm\node_modules\opencode-ai\bin\opencode.exe', 'rb') as f:
    data = f.read()

pos = data.find(b'Subscribe to OpenCode Go')
if pos != -1:
    print('CONTEXT:')
    print(data[pos-500:pos+200].decode('utf-8', errors='ignore'))
