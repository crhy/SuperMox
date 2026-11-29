qemu-server (9.2.13) trixie; urgency=medium

  * migrate: wait for the 'failing' migration status introduced with QEMU 11.0
            push @$cmd, '-cpu', 'host';
        }

        my $rc = run_command($cmd, noerr => 1, quiet => 0);
        die "QEMU flag querying VM exited with code " . $rc if $rc;

        my $model = { name => $kvm ? 'host' : 'max' };
        $model->{props} = { 'hv-passthrough' => JSON::true } if $kvm && $arch eq 'x86_64';
        };
        my $err = $@;

        # force stop with 10 sec timeout and 'nocheck', always stop, even if QMP failed
        vm_stop(undef, $fakevmid, 1, 1, 10, 0, 1);

        die $err if $err;

        return [sort keys %$flags];
