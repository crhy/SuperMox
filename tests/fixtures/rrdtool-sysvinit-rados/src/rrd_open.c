
        if (rdwr & RRD_LOCK) {
            /* Note: rados read lock is not implemented.  See rrd_lock(). */
            if (rrd_rwlock(rrd_file, rdwr & RRD_READWRITE) != 0) {
                rrd_set_error("could not lock RRD");
                goto out_close;
            }
