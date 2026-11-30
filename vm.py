import sys

import paramiko

sys.stdout.reconfigure(encoding="utf-8", errors="replace")

HOST = "192.168.51.129"
USER = "kali"
PASSWORD = "kali"

client = paramiko.SSHClient()
client.set_missing_host_key_policy(paramiko.AutoAddPolicy())
client.connect(HOST, username=USER, password=PASSWORD, timeout=20,
               allow_agent=False, look_for_keys=False)

cmd = sys.argv[1] if len(sys.argv) > 1 else "echo hello"
escaped = cmd.replace("'", "'\\''")
full = "printf '%s\\n' '" + PASSWORD + "' | sudo -S -p '' bash -c '" + escaped + "'"

stdin, stdout, stderr = client.exec_command(full, timeout=1800)
for line in stdout:
    sys.stdout.write(line)
    sys.stdout.flush()
err = stderr.read().decode("utf-8", errors="replace")
if err.strip():
    sys.stdout.write("\n--- stderr ---\n" + err)
code = stdout.channel.recv_exit_status()
client.close()
print("\n[exit %d]" % code)
sys.exit(code)
