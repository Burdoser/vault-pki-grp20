import os
import sys

import paramiko

HOST = "192.168.51.129"
USER = "kali"
PASSWORD = "kali"

client = paramiko.SSHClient()
client.set_missing_host_key_policy(paramiko.AutoAddPolicy())
client.connect(HOST, username=USER, password=PASSWORD, timeout=20,
               allow_agent=False, look_for_keys=False)

sftp = client.open_sftp()
for pair in sys.argv[1:]:
    local, remote = pair.split("=", 1)
    parent = remote.rsplit("/", 1)[0]
    if parent:
        parts = [p for p in parent.split("/") if p]
        path = ""
        for part in parts:
            path = path + "/" + part
            try:
                sftp.stat(path)
            except IOError:
                try:
                    sftp.mkdir(path)
                except IOError:
                    pass
    sftp.put(local, remote)
    print("uploaded %s -> %s" % (local, remote))
sftp.close()
client.close()
