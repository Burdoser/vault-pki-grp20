import os
import sys
import time

import paramiko

HOST = "192.168.51.129"
USER = "kali"
PASSWORD = os.environ.get("VM_PASS", "kali")
LOCAL_SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "setup-all.sh")
REMOTE_SCRIPT = "/home/kali/setup-all.sh"
REMOTE = (
    "printf '%s\\n' '" + PASSWORD + "' | "
    "sudo -S -p '' bash -c 'bash /home/kali/setup-all.sh 2>&1 | tee /home/kali/setup.log'"
)


def main():
    print("=== GROUPE 20 - Installation sur la VM Serveur ===")
    print("Connexion a %s@%s ..." % (USER, HOST), flush=True)

    client = paramiko.SSHClient()
    client.set_missing_host_key_policy(paramiko.AutoAddPolicy())
    client.connect(
        HOST,
        username=USER,
        password=PASSWORD,
        timeout=20,
        allow_agent=False,
        look_for_keys=False,
    )

    print("Envoi du script %s ..." % LOCAL_SCRIPT, flush=True)
    sftp = client.open_sftp()
    sftp.put(LOCAL_SCRIPT, REMOTE_SCRIPT)
    sftp.chmod(REMOTE_SCRIPT, 0o644)
    sftp.close()
    print("Script envoye. Lancement de setup-all.sh (10-20 minutes).\n", flush=True)

    chan = client.get_transport().open_session()
    chan.exec_command(REMOTE)

    idle_since = time.time()
    while True:
        if chan.recv_ready():
            data = chan.recv(65536)
            if not data:
                break
            sys.stdout.write(data.decode("utf-8", errors="replace"))
            sys.stdout.flush()
            idle_since = time.time()
        elif chan.exit_status_ready():
            break
        else:
            time.sleep(0.2)
            if time.time() - idle_since > 1200:
                print("\n[xx] Aucune sortie depuis 20 minutes, abandon.", flush=True)
                break

    while chan.recv_ready():
        sys.stdout.write(chan.recv(65536).decode("utf-8", errors="replace"))
        sys.stdout.flush()

    code = chan.recv_exit_status()
    client.close()

    print("\n" + "=" * 70)
    if code == 0:
        print("TERMINE AVEC SUCCES (code 0)")
    else:
        print("FIN AVEC ERREUR (code %d)" % code)
        print("Journal complet sur la VM : less /home/kali/setup.log")
    print("=" * 70)
    return code


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as exc:
        print("\n[xx] %s: %s" % (type(exc).__name__, exc))
        sys.exit(1)
