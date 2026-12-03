mkfile_path := $(abspath $(lastword $(MAKEFILE_LIST)))
mkfile_dir := $(dir $(mkfile_path))

COCOAPODS_EXISTS:=$(shell gem list -i cocoapods)

BOOST_FRAMEWORK_PATH=boost-iosx/frameworks

.PHONY: cocoapads boost-build boost-clean librime-check librime-build librime-clean

cocoapods:
	$(info gem cocoapads check)
ifeq ($(COCOAPODS_EXISTS), true)
	$(info cocoapads installed)
else
	$(info need install cocoapads)
	sudo gem install cocoapods
endif

boost-build: cocoapods
	$(info boost build begin)
	# NOTE (fork, 2026-12-03): upstream boost-iosx dropped its root Makefile
	# (the old `make -C boost-iosx build` now fails with "No rule to make
	# target 'build'"); it builds via scripts/build.sh. Build only the
	# slices librimeBuild.sh links: iOS device (ios-arm64) + arm64 simulator
	# (iossim expands to the host arch), and only the compiled libs librime
	# needs (filesystem + regex per librime/CMakeLists, plus atomic).
	# ICU comes from the CI step's ICU4C_RELEASE_LINK prebuilt download.
	cd boost-iosx && bash scripts/build.sh -p=ios,iossim -l=atomic,filesystem,regex
	mkdir -p Frameworks && \
		cp -rf ${BOOST_FRAMEWORK_PATH}/boost_atomic.xcframework Frameworks && \
		cp -rf ${BOOST_FRAMEWORK_PATH}/boost_filesystem.xcframework Frameworks && \
		cp -rf ${BOOST_FRAMEWORK_PATH}/boost_regex.xcframework Frameworks

boost-clean:
	rm -rf boost-iosx/frameworks boost-iosx/boost boost-iosx/frameworks.built.platforms boost-iosx/frameworks.built.libs

librime-check:
	# brew install cmake
	@[ -f `which cmake` ] || { echo "Install cmake first"; exit 1; }

librime-build: librime-check
	# NOTE (fork, 2026-11-24): do NOT run `git submodule update --init` here.
	# The pinned boost-iosx commit d7517e2 no longer exists upstream
	# (force-pushed away), so updating the root submodules fails with
	# "not our ref". CI clones both submodules manually at valid refs
	# (see ci.yaml "Checkout submodules"); librime's own submodules are
	# initialized inside librimeBuild.sh.
	${mkfile_dir}/librimeBuild.sh

librime-clean:
	rm -rf ${mkfile_dir}/librime.patch.apply
	rm -rf librime Frameworks/lib*.xcframework lib/*