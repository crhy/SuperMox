






































deb $(DBG_DEB) $(LIB_DEB): $(DEB)
$(DEB): $(BUILDDIR)
	cd $(BUILDDIR); dpkg-buildpackage -b -us -uc
	lintian $(DEB)

sbuild: $(DSC)
	sbuild $(DSC)
