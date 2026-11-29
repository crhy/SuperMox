









PERL_DOC_INC_DIRS:=..

SUBDIRS=Cluster CLI API2
SOURCES=IPCC.pm Cluster.pm Corosync.pm RRD.pm DataCenterConfig.pm Notify.pm SSHInfo.pm

all:

.PHONY: install
install: pvecm $(SOURCES) IPCC.so pvecm.1 pvecm.bash-completion pvecm.zsh-completion datacenter.cfg.5
	install -D -m 0755 pvecm $(DESTDIR)/usr/bin/pvecm
	install -d $(PVEDIR)
	for f in $(SOURCES); do install -m 0664 $$f $(PVEDIR)/$$f; done
	install -D IPCC.so $(PVE_VENDORARCH)/IPCC.so
	install -D pvecm.1 $(MAN)/man1/pvecm.1
	install -D datacenter.cfg.5 $(MAN)/man5/datacenter.cfg.5
	install -m 0644 -D pvecm.bash-completion $(BASHCOMPLETION)/pvecm
	install -m 0644 -D pvecm.zsh-completion $(ZSHCOMPLETION)/_pvecm
	for d in $(SUBDIRS); do $(MAKE) -C $$d install; done

%.bash-completion:
































-include /usr/share/pve-doc-generator/pve-doc-generator.mk

.PHONY: clean
clean:
	$(MAKE) cleanup-docgen
