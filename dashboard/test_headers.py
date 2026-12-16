import urllib.request
import json

def test_model_with_key(key, model):
    payload = json.dumps({
        'model': model,
        'messages': [{'role': 'user', 'content': 'hi'}]
    }).encode('utf-8')
    
    headers = {
        'Authorization': f'Bearer {key}',
        'Content-Type': 'application/json',
        'User-Agent': 'opencode/1.18.35',
        'x-opencode-client': 'cli',
        'x-opencode-session': 'ses_test123',
        'x-opencode-request': 'req_test123',
        'x-session-affinity': 'ses_test123'
    }
    
    req = urllib.request.Request(
        'https://opencode.ai/zen/v1/chat/completions',
        data=payload,
        headers=headers
    )
    
    try:
        with urllib.request.urlopen(req, timeout=15) as r:
            body = r.read().decode('utf-8')
            res = json.loads(body)
            msg = res.get('choices', [{}])[0].get('message', {}).get('content', '')
            print(f"[{model}] SUCCESS: {msg.strip()[:40]}")
            return True, msg
    except urllib.error.HTTPError as e:
        err_body = e.read().decode('utf-8', errors='ignore')
        print(f"[{model}] HTTP {e.code}: {err_body}")
        return False, err_body
    except Exception as e:
        print(f"[{model}] ERROR: {e}")
        return False, str(e)

# Test key 1 (laurmj4)
k_laur = 'oc_sk_63456bce9e22_1XskkotAcGzltIkcciH-UbCl2jfv6IaC'
# Test key 2 (hsps2588)
k_hsps = 'oc_sk_a392410955ce_MLtI3CfjicOTjEbwbzYPeUp0OuWeK6Dq'

models = [
    'deepseek-v4.1-flash-free',
    'nemotron-3.5-lightning-free',
    'mimo-v2.6-flash-free',
    'glm-5.3-flash-free',
    'big-pickle'
]

print("--- Testing key 1 (laurmj4) ---")
for m in models:
    test_model_with_key(k_laur, m)

print("\n--- Testing key 2 (hsps2588) ---")
for m in models:
    test_model_with_key(k_hsps, m)
