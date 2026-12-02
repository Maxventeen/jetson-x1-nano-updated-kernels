# Loaded after NVIDIA's Makefile by 02-build-oot.sh (make -f Makefile -f this). Replaces the
# nvidia-display stage: that is Orin's display engine (nvdisplay, not shipped in these sources);
# T210 drives its display with tegra-drm. Also skips nvidia-headers, which only feeds that stage
# and copies the whole kernel tree (1.7 GB) into out/.
nvidia-headers: ;
nvidia-display:
	@echo "make modules - nvidia-display ... skipped (T210 uses tegra-drm, not nvdisplay)"
