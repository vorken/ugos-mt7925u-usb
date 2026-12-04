# Copy this file to nas-config.psd1 (ignored by git) and fill in your own values.
@{
    # IP address or host name of the NAS
    Nas     = '192.168.1.10'
    # NAS account with SSH access and sudo rights
    User    = 'admin'
    # Optional: SSH private key; leave empty to type the SSH password instead
    KeyPath = '~\.ssh\id_ed25519'
    # Work folder on a data volume (needs several GB free): kernel source, build, logs
    WorkDir = '/volume1/docker/kbuild'
}
