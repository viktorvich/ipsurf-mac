# Contributing to IPSurf for Mac

## Report an issue

Include your IPSurf version from **IPSurf for Mac → About IPSurf for Mac**, your macOS version, what you expected and the steps
that reproduce the problem. For connection issues, **Server → Connection Log…** offers an address-redacted log. Check the
log and screenshots for anything private before sharing them. Report leaks, broken profile isolation or key revocation
privately through the repository's Security tab. [Security policy](SECURITY.md)

## Build and test

- Follow the [build instructions](README.md#build-from-source) on Apple silicon. The official CEF build can be used for unit
  tests. Browsing requires the patched engine and a signed app with the network filter entitlement.
- Run `tools/test.sh`. Record the behavior you checked on an installed build as well if your contribution changes routing,
  network filtering or recovery. [Testing guide](docs/TESTING.md)
- For a server change, test a new installation and an upgrade. The installer is shared with IPSurf for iPhone, so mention any
  change to the profile or installer contract in the pull request.
- Update English and Russian strings together. Describe behavior changes at the top of the changelog and include screenshots
  for interface changes when they can be shared safely. [English changelog](CHANGELOG.md), [русский журнал](CHANGELOG.ru.md)
