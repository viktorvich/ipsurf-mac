# Security

IPSurf for Mac makes one narrow promise: websites opened in it are reached only through your server, which they see by its
address, and nothing of the browser's traffic leaves your Mac another way. The server's public address is checked before
pages pass and again while they do; an address a provider's NAT in front of the server changes between two checks is outside
that promise. A way around that — a connection past the server, one server's browser data in another,
a key or management access that outlives its revocation, a page or file that makes the app run something — is a security bug.

Please report it privately through GitHub's **Report a vulnerability** (the Security tab of this repository), not in a public
issue. Include the macOS version, the app's version (**IPSurf for Mac → About IPSurf for Mac**) and, if you can, the result of
**Server → Leak Test** and the connection log (**Server → Connection Log…** hides every address). We answer within a week.

What is measured and what is not: [docs/LEAKS.md](docs/LEAKS.md). How it is built: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).
