

































        let pendingText = nodeTooOld
            ? Ext.String.format(
                  gettext(
                      'Assigned with the next configuration change on a node with Proxmox VE {0} or newer',
                  ),
                  minVersion,
              )
