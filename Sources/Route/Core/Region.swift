import Foundation

/// Where websites think this browser is. The IP address already says «the server's country»; the
/// clock should say the same, or a page sees the Mac's clock behind another country's address. The
/// time zone and the country of the exit address are asked once per address through the tunnel
/// itself (the services see only the exit address, like any website) and kept. The app starts the
/// browser with that zone; the profile views show the country. Used on the main queue.
final class Region {
    private let defaults: UserDefaults
    private let zonesKey = "exitZones"  // [exit IPv4: IANA zone]
    private let countriesKey = "exitCountries"  // [exit IPv4: ISO 3166 code]
    private var asking: Set<String> = []
    var onChange: (() -> Void)?

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private var zones: [String: String] {
        get { defaults.dictionary(forKey: zonesKey) as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: zonesKey) }
    }
    private var countries: [String: String] {
        get { defaults.dictionary(forKey: countriesKey) as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: countriesKey) }
    }

    func knownZone(for ip: String?) -> String? { ip.flatMap { zones[$0] } }
    func knownCountry(for ip: String?) -> String? { ip.flatMap { countries[$0] } }
    /// Both are known: nothing to ask.
    func isKnown(_ ip: String) -> Bool { zones[ip] != nil && countries[ip] != nil }

    /// Ask the zone and country of `ip` through the tunnel. `done` is called once: with the
    /// zone, or with nil after `wait` seconds (the answer is still stored when it comes later,
    /// and pages get it from their next load). Three independent services, the first valid
    /// answer wins.
    func lookup(_ ip: String, through session: URLSession, wait: TimeInterval = 6, done: @escaping (String?) -> Void) {
        var finished = false
        let finish: (String?, String?) -> Void = { zone, country in
            DispatchQueue.main.async {
                var changed = false
                if let zone, self.zones[ip] != zone {
                    var all = self.zones
                    if all.count > 64 { all.removeAll() }
                    all[ip] = zone
                    self.zones = all
                    changed = true
                }
                if let country, self.countries[ip] != country {
                    var all = self.countries
                    if all.count > 64 { all.removeAll() }
                    all[ip] = country
                    self.countries = all
                    changed = true
                }
                if changed { self.onChange?() }
                self.asking.remove(ip)
                if !finished {
                    finished = true
                    done(zone)
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
            if !finished {
                finished = true
                done(nil)
            }
        }
        guard !asking.contains(ip) else { return }
        asking.insert(ip)
        func json(_ data: Data) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] }
        // Each service answers {zone, country} for the address the request comes from.
        let services: [(URL, (Data) -> (String?, String?))] = [
            (
                URL(string: "https://ipapi.co/json/")!,
                { data in
                    let o = json(data)
                    return (o?["timezone"] as? String, o?["country_code"] as? String)
                }
            ),
            (
                URL(string: "https://ipwho.is/?fields=timezone,country_code")!,
                { data in
                    let o = json(data)
                    return ((o?["timezone"] as? [String: Any])?["id"] as? String, o?["country_code"] as? String)
                }
            ),
            (
                URL(string: "https://api.ip.sb/geoip")!,
                { data in
                    let o = json(data)
                    return (o?["timezone"] as? String, o?["country_code"] as? String)
                }
            ),
        ]
        func attempt(_ i: Int) {
            guard i < services.count else {
                finish(nil, nil)
                return
            }
            var request = URLRequest(url: services[i].0, timeoutInterval: 5)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            session.dataTask(with: request) { data, response, error in
                let ok = error == nil && (response as? HTTPURLResponse)?.statusCode == 200
                let (z, c) = ok ? data.map(services[i].1) ?? (nil, nil) : (nil, nil)
                let zone = z?.trimmingCharacters(in: .whitespacesAndNewlines)
                let country = c?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                let validZone = zone.flatMap { $0.contains("/") && TimeZone(identifier: $0) != nil ? $0 : nil }
                let validCountry = country.flatMap {
                    $0.count == 2 && $0.allSatisfy { $0.isASCII && $0.isLetter } ? $0 : nil
                }
                if validZone != nil { finish(validZone, validCountry) } else { attempt(i + 1) }
            }.resume()
        }
        attempt(0)
    }
}
