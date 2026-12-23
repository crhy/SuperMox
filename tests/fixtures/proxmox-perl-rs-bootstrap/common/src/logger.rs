        .parse()
        .map_err(Error::from)
        .and_then(|default_log_level| {
            proxmox_log::Logger::from_env(env_var_name, default_log_level)
                .stderr_pve()
                .journald()
                .init()
        })
    {
