import CoreLocation
import Foundation

struct TransitStation: Identifiable, Hashable, Codable, Sendable {
    let stopID: String
    let name: String
    let subtitle: String
    let latitude: Double?
    let longitude: Double?

    nonisolated init(
        stopID: String,
        name: String,
        subtitle: String,
        latitude: Double? = nil,
        longitude: Double? = nil
    ) {
        self.stopID = stopID
        self.name = name
        self.subtitle = subtitle
        self.latitude = latitude
        self.longitude = longitude
    }

    nonisolated var id: String { stopID }

    nonisolated var location: CLLocation? {
        guard let latitude, let longitude else {
            return nil
        }

        return CLLocation(latitude: latitude, longitude: longitude)
    }

    nonisolated static let line1Stops: [TransitStation] =
        line1StationPairs.flatMap { [$0.northboundStop, $0.southboundStop] }

    nonisolated static let line2Stops: [TransitStation] =
        line2StationPairs.flatMap { [$0.northboundStop, $0.southboundStop] }

    nonisolated static let allStationPairs: [TransitStationPair] = {
        var seen: Set<String> = []
        return (line1StationPairs + line2StationPairs).filter { seen.insert($0.id).inserted }
    }()

    nonisolated fileprivate static let line1StationIDSet: Set<String> =
        Set(line1StationPairs.map(\.id))

    nonisolated fileprivate static let line2StationIDSet: Set<String> =
        Set(line2StationPairs.map(\.id))

    nonisolated private static let stationPairByID: [String: TransitStationPair] =
        Dictionary(uniqueKeysWithValues: allStationPairs.map { ($0.id, $0) })

    nonisolated private static let stationPairByStopID: [String: TransitStationPair] = {
        var map: [String: TransitStationPair] = [:]
        for pair in allStationPairs {
            map[pair.northboundStop.stopID] = pair
            map[pair.southboundStop.stopID] = pair
        }
        return map
    }()

    nonisolated private static let stopByID: [String: TransitStation] = {
        var map: [String: TransitStation] = [:]
        for pair in allStationPairs {
            map[pair.northboundStop.stopID] = pair.northboundStop
            map[pair.southboundStop.stopID] = pair.southboundStop
        }
        return map
    }()

    nonisolated static let hubStationIDs: [String] = [
        "Westlake Station",
        "University of Washington Station",
        "SeaTac/Airport Station",
        "Bellevue Downtown",
    ]

    nonisolated static let showcaseStationIDs: [String] = [
        "Westlake Station",
        "University of Washington Station",
        "Capitol Hill Station",
        "Northgate Station",
        "SeaTac/Airport Station",
        "Bellevue Downtown",
    ]

    nonisolated static let hubStationPairs: [TransitStationPair] =
        hubStationIDs.compactMap { stationPairByID[$0] }

    nonisolated static let showcaseStationPairs: [TransitStationPair] =
        showcaseStationIDs.compactMap { stationPairByID[$0] }

    nonisolated static func quickStartStationPairs(
        isLocationAuthorized: Bool,
        userLocation: CLLocation?
    ) -> [TransitStationPair] {
        if isLocationAuthorized,
           let userLocation,
           let nearest = TransitStationPair.nearestStationPair(to: userLocation, for: .allRail) {
            return [nearest]
        }
        return hubStationPairs
    }

    nonisolated static func stationPairs(for method: TransitMethod) -> [TransitStationPair] {
        switch method {
        case .line1:
            return line1StationPairs
        case .line2:
            return line2StationPairs
        case .allRail:
            return allStationPairs
        }
    }

    nonisolated static let line1StationPairs: [TransitStationPair] = [
        TransitStationPair(
            name: "Lynnwood City Center",
            northboundStop: TransitStation(
                stopID: "40_N23-T1",
                name: "Lynnwood City Center",
                subtitle: "Northbound to Lynnwood City Center",
                latitude: 47.815876,
                longitude: -122.294275
            ),
            southboundStop: TransitStation(
                stopID: "40_N23-T2",
                name: "Lynnwood City Center",
                subtitle: "Southbound to Federal Way Downtown",
                latitude: 47.815403,
                longitude: -122.295185
            )
        ),
        TransitStationPair(
            name: "Mountlake Terrace",
            northboundStop: TransitStation(
                stopID: "40_N19-T1",
                name: "Mountlake Terrace",
                subtitle: "Northbound to Lynnwood City Center",
                latitude: 47.785448,
                longitude: -122.314761
            ),
            southboundStop: TransitStation(
                stopID: "40_N19-T2",
                name: "Mountlake Terrace",
                subtitle: "Southbound to Federal Way Downtown",
                latitude: 47.784548,
                longitude: -122.314801
            )
        ),
        TransitStationPair(
            name: "Shoreline North/185th",
            northboundStop: TransitStation(
                stopID: "40_N17-T1",
                name: "Shoreline North/185th",
                subtitle: "Northbound to Lynnwood City Center",
                latitude: 47.764477,
                longitude: -122.322731
            ),
            southboundStop: TransitStation(
                stopID: "40_N17-T2",
                name: "Shoreline North/185th",
                subtitle: "Southbound to Federal Way Downtown",
                latitude: 47.763699,
                longitude: -122.323048
            )
        ),
        TransitStationPair(
            name: "Shoreline South/148th",
            northboundStop: TransitStation(
                stopID: "40_N15-T1",
                name: "Shoreline South/148th",
                subtitle: "Northbound to Lynnwood City Center",
                latitude: 47.736499,
                longitude: -122.325446
            ),
            southboundStop: TransitStation(
                stopID: "40_N15-T2",
                name: "Shoreline South/148th",
                subtitle: "Southbound to Federal Way Downtown",
                latitude: 47.735753,
                longitude: -122.32504
            )
        ),
        TransitStationPair(
            name: "Northgate Station",
            northboundStop: TransitStation(
                stopID: "40_990006",
                name: "Northgate Station",
                subtitle: "Northbound to Lynnwood City Center",
                latitude: 47.703414,
                longitude: -122.328244
            ),
            southboundStop: TransitStation(
                stopID: "40_990005",
                name: "Northgate Station",
                subtitle: "Southbound to Federal Way Downtown",
                latitude: 47.702662,
                longitude: -122.32832
            )
        ),
        TransitStationPair(
            name: "Roosevelt Station",
            northboundStop: TransitStation(
                stopID: "40_990004",
                name: "Roosevelt Station",
                subtitle: "Northbound to Lynnwood City Center",
                latitude: 47.677081,
                longitude: -122.315928
            ),
            southboundStop: TransitStation(
                stopID: "40_990003",
                name: "Roosevelt Station",
                subtitle: "Southbound to Federal Way Downtown",
                latitude: 47.676107,
                longitude: -122.316041
            )
        ),
        TransitStationPair(
            name: "U District Station",
            northboundStop: TransitStation(
                stopID: "40_990002",
                name: "U District Station",
                subtitle: "Northbound to Lynnwood City Center",
                latitude: 47.660749,
                longitude: -122.314067
            ),
            southboundStop: TransitStation(
                stopID: "40_990001",
                name: "U District Station",
                subtitle: "Southbound to Federal Way Downtown",
                latitude: 47.659875,
                longitude: -122.314194
            )
        ),
        TransitStationPair(
            name: "University of Washington Station",
            northboundStop: TransitStation(
                stopID: "40_99605",
                name: "University of Washington Station",
                subtitle: "Northbound to Lynnwood City Center",
                latitude: 47.650312,
                longitude: -122.303736
            ),
            southboundStop: TransitStation(
                stopID: "40_99604",
                name: "University of Washington Station",
                subtitle: "Southbound to Federal Way Downtown",
                latitude: 47.649349,
                longitude: -122.303795
            )
        ),
        TransitStationPair(
            name: "Capitol Hill Station",
            northboundStop: TransitStation(
                stopID: "40_99603",
                name: "Capitol Hill Station",
                subtitle: "Northbound to Lynnwood City Center",
                latitude: 47.619621,
                longitude: -122.320038
            ),
            southboundStop: TransitStation(
                stopID: "40_99610",
                name: "Capitol Hill Station",
                subtitle: "Southbound to Federal Way Downtown",
                latitude: 47.61956,
                longitude: -122.320389
            )
        ),
        TransitStationPair(
            name: "Westlake Station",
            northboundStop: TransitStation(
                stopID: "40_1121",
                name: "Westlake Station",
                subtitle: "Northbound to Lynnwood City Center",
                latitude: 47.611759,
                longitude: -122.335785
            ),
            southboundStop: TransitStation(
                stopID: "40_1108",
                name: "Westlake Station",
                subtitle: "Southbound to Federal Way Downtown",
                latitude: 47.61145,
                longitude: -122.337532
            )
        ),
        TransitStationPair(
            name: "Symphony Station",
            northboundStop: TransitStation(
                stopID: "40_565",
                name: "Symphony Station",
                subtitle: "Northbound to Lynnwood City Center",
                latitude: 47.608246,
                longitude: -122.336166
            ),
            southboundStop: TransitStation(
                stopID: "40_455",
                name: "Symphony Station",
                subtitle: "Southbound to Federal Way Downtown",
                latitude: 47.607246,
                longitude: -122.335754
            )
        ),
        TransitStationPair(
            name: "Pioneer Square Station",
            northboundStop: TransitStation(
                stopID: "40_532",
                name: "Pioneer Square Station",
                subtitle: "Northbound to Lynnwood City Center",
                latitude: 47.603199,
                longitude: -122.331581
            ),
            southboundStop: TransitStation(
                stopID: "40_501",
                name: "Pioneer Square Station",
                subtitle: "Southbound to Federal Way Downtown",
                latitude: 47.602139,
                longitude: -122.331055
            )
        ),
        TransitStationPair(
            name: "International District/Chinatown Station",
            northboundStop: TransitStation(
                stopID: "40_621",
                name: "International District/Chinatown Station",
                subtitle: "Northbound to Lynnwood City Center",
                latitude: 47.598438,
                longitude: -122.32782
            ),
            southboundStop: TransitStation(
                stopID: "40_623",
                name: "International District/Chinatown Station",
                subtitle: "Southbound to Federal Way Downtown",
                latitude: 47.59766,
                longitude: -122.328217
            )
        ),
        TransitStationPair(
            name: "Stadium Station",
            northboundStop: TransitStation(
                stopID: "40_99260",
                name: "Stadium Station",
                subtitle: "Northbound to Lynnwood City Center",
                latitude: 47.592285,
                longitude: -122.326988
            ),
            southboundStop: TransitStation(
                stopID: "40_99101",
                name: "Stadium Station",
                subtitle: "Southbound to Federal Way Downtown",
                latitude: 47.591824,
                longitude: -122.327354
            )
        ),
        TransitStationPair(
            name: "SODO Station",
            northboundStop: TransitStation(
                stopID: "40_99256",
                name: "SODO Station",
                subtitle: "Northbound to Lynnwood City Center",
                latitude: 47.580589,
                longitude: -122.327263
            ),
            southboundStop: TransitStation(
                stopID: "40_99111",
                name: "SODO Station",
                subtitle: "Southbound to Federal Way Downtown",
                latitude: 47.579952,
                longitude: -122.327522
            )
        ),
        TransitStationPair(
            name: "Beacon Hill Station",
            northboundStop: TransitStation(
                stopID: "40_99240",
                name: "Beacon Hill Station",
                subtitle: "Northbound to Lynnwood City Center",
                latitude: 47.579678,
                longitude: -122.311401
            ),
            southboundStop: TransitStation(
                stopID: "40_99121",
                name: "Beacon Hill Station",
                subtitle: "Southbound to Federal Way Downtown",
                latitude: 47.579124,
                longitude: -122.311279
            )
        ),
        TransitStationPair(
            name: "Mount Baker Station",
            northboundStop: TransitStation(
                stopID: "40_55860",
                name: "Mount Baker Station",
                subtitle: "Northbound to Lynnwood City Center",
                latitude: 47.576992,
                longitude: -122.297867
            ),
            southboundStop: TransitStation(
                stopID: "40_55949",
                name: "Mount Baker Station",
                subtitle: "Southbound to Federal Way Downtown",
                latitude: 47.576439,
                longitude: -122.297737
            )
        ),
        TransitStationPair(
            name: "Columbia City Station",
            northboundStop: TransitStation(
                stopID: "40_55778",
                name: "Columbia City Station",
                subtitle: "Northbound to Lynnwood City Center",
                latitude: 47.56028,
                longitude: -122.292892
            ),
            southboundStop: TransitStation(
                stopID: "40_56039",
                name: "Columbia City Station",
                subtitle: "Southbound to Federal Way Downtown",
                latitude: 47.559025,
                longitude: -122.292389
            )
        ),
        TransitStationPair(
            name: "Othello Station",
            northboundStop: TransitStation(
                stopID: "40_55656",
                name: "Othello Station",
                subtitle: "Northbound to Lynnwood City Center",
                latitude: 47.538502,
                longitude: -122.281693
            ),
            southboundStop: TransitStation(
                stopID: "40_56159",
                name: "Othello Station",
                subtitle: "Southbound to Federal Way Downtown",
                latitude: 47.537529,
                longitude: -122.281471
            )
        ),
        TransitStationPair(
            name: "Rainier Beach Station",
            northboundStop: TransitStation(
                stopID: "40_55578",
                name: "Rainier Beach Station",
                subtitle: "Northbound to Lynnwood City Center",
                latitude: 47.522953,
                longitude: -122.279083
            ),
            southboundStop: TransitStation(
                stopID: "40_56173",
                name: "Rainier Beach Station",
                subtitle: "Southbound to Federal Way Downtown",
                latitude: 47.522266,
                longitude: -122.279587
            )
        ),
        TransitStationPair(
            name: "Tukwila International Boulevard Station",
            northboundStop: TransitStation(
                stopID: "40_99905",
                name: "Tukwila International Boulevard Station",
                subtitle: "Northbound to Lynnwood City Center",
                latitude: 47.463924,
                longitude: -122.288002
            ),
            southboundStop: TransitStation(
                stopID: "40_99900",
                name: "Tukwila International Boulevard Station",
                subtitle: "Southbound to Federal Way Downtown",
                latitude: 47.464272,
                longitude: -122.288399
            )
        ),
        TransitStationPair(
            name: "SeaTac/Airport Station",
            northboundStop: TransitStation(
                stopID: "40_99903",
                name: "SeaTac/Airport Station",
                subtitle: "Northbound to Lynnwood City Center",
                latitude: 47.445053,
                longitude: -122.296692
            ),
            southboundStop: TransitStation(
                stopID: "40_99904",
                name: "SeaTac/Airport Station",
                subtitle: "Southbound to Federal Way Downtown",
                latitude: 47.444969,
                longitude: -122.297028
            )
        ),
        TransitStationPair(
            name: "Angle Lake Station",
            northboundStop: TransitStation(
                stopID: "40_99913",
                name: "Angle Lake Station",
                subtitle: "Northbound to Lynnwood City Center",
                latitude: 47.423025,
                longitude: -122.297765
            ),
            southboundStop: TransitStation(
                stopID: "40_99914",
                name: "Angle Lake Station",
                subtitle: "Southbound to Federal Way Downtown",
                latitude: 47.422145,
                longitude: -122.297834
            )
        ),
        TransitStationPair(
            name: "Kent Des Moines Station",
            northboundStop: TransitStation(
                stopID: "40_S03-T1",
                name: "Kent Des Moines Station",
                subtitle: "Northbound to Lynnwood City Center",
                latitude: 47.389904,
                longitude: -122.294272
            ),
            southboundStop: TransitStation(
                stopID: "40_S03-T2",
                name: "Kent Des Moines Station",
                subtitle: "Southbound to Federal Way Downtown",
                latitude: 47.389185,
                longitude: -122.294524
            )
        ),
        TransitStationPair(
            name: "Star Lake Station",
            northboundStop: TransitStation(
                stopID: "40_S05-T1",
                name: "Star Lake Station",
                subtitle: "Northbound to Lynnwood City Center",
                latitude: 47.359625,
                longitude: -122.297205
            ),
            southboundStop: TransitStation(
                stopID: "40_S05-T2",
                name: "Star Lake Station",
                subtitle: "Southbound to Federal Way Downtown",
                latitude: 47.359011,
                longitude: -122.297634
            )
        ),
        TransitStationPair(
            name: "Federal Way Downtown Station",
            northboundStop: TransitStation(
                stopID: "40_S07-T2",
                name: "Federal Way Downtown Station",
                subtitle: "Northbound to Lynnwood City Center",
                latitude: 47.316241,
                longitude: -122.303689
            ),
            southboundStop: TransitStation(
                stopID: "40_S07-T1",
                name: "Federal Way Downtown Station",
                subtitle: "Southbound to Federal Way Downtown",
                latitude: 47.316208,
                longitude: -122.303587
            )
        ),
    ]

    nonisolated static let line2StationPairs: [TransitStationPair] = [
        TransitStationPair(
            name: "Lynnwood City Center",
            northboundStop: TransitStation(
                stopID: "40_N23-T1",
                name: "Lynnwood City Center",
                subtitle: "Toward Lynnwood City Center",
                latitude: 47.815876,
                longitude: -122.294275
            ),
            southboundStop: TransitStation(
                stopID: "40_N23-T2",
                name: "Lynnwood City Center",
                subtitle: "Toward Downtown Redmond",
                latitude: 47.815403,
                longitude: -122.295185
            )
        ),
        TransitStationPair(
            name: "Mountlake Terrace",
            northboundStop: TransitStation(
                stopID: "40_N19-T1",
                name: "Mountlake Terrace",
                subtitle: "Toward Lynnwood City Center",
                latitude: 47.785448,
                longitude: -122.314761
            ),
            southboundStop: TransitStation(
                stopID: "40_N19-T2",
                name: "Mountlake Terrace",
                subtitle: "Toward Downtown Redmond",
                latitude: 47.784548,
                longitude: -122.314801
            )
        ),
        TransitStationPair(
            name: "Shoreline North/185th",
            northboundStop: TransitStation(
                stopID: "40_N17-T1",
                name: "Shoreline North/185th",
                subtitle: "Toward Lynnwood City Center",
                latitude: 47.764477,
                longitude: -122.322731
            ),
            southboundStop: TransitStation(
                stopID: "40_N17-T2",
                name: "Shoreline North/185th",
                subtitle: "Toward Downtown Redmond",
                latitude: 47.763699,
                longitude: -122.323048
            )
        ),
        TransitStationPair(
            name: "Shoreline South/148th",
            northboundStop: TransitStation(
                stopID: "40_N15-T1",
                name: "Shoreline South/148th",
                subtitle: "Toward Lynnwood City Center",
                latitude: 47.736499,
                longitude: -122.325446
            ),
            southboundStop: TransitStation(
                stopID: "40_N15-T2",
                name: "Shoreline South/148th",
                subtitle: "Toward Downtown Redmond",
                latitude: 47.735753,
                longitude: -122.32504
            )
        ),
        TransitStationPair(
            name: "Northgate Station",
            northboundStop: TransitStation(
                stopID: "40_990006",
                name: "Northgate Station",
                subtitle: "Toward Lynnwood City Center",
                latitude: 47.703414,
                longitude: -122.328244
            ),
            southboundStop: TransitStation(
                stopID: "40_990005",
                name: "Northgate Station",
                subtitle: "Toward Downtown Redmond",
                latitude: 47.702662,
                longitude: -122.32832
            )
        ),
        TransitStationPair(
            name: "Roosevelt Station",
            northboundStop: TransitStation(
                stopID: "40_990004",
                name: "Roosevelt Station",
                subtitle: "Toward Lynnwood City Center",
                latitude: 47.677081,
                longitude: -122.315928
            ),
            southboundStop: TransitStation(
                stopID: "40_990003",
                name: "Roosevelt Station",
                subtitle: "Toward Downtown Redmond",
                latitude: 47.676107,
                longitude: -122.316041
            )
        ),
        TransitStationPair(
            name: "U District Station",
            northboundStop: TransitStation(
                stopID: "40_990002",
                name: "U District Station",
                subtitle: "Toward Lynnwood City Center",
                latitude: 47.660749,
                longitude: -122.314067
            ),
            southboundStop: TransitStation(
                stopID: "40_990001",
                name: "U District Station",
                subtitle: "Toward Downtown Redmond",
                latitude: 47.659875,
                longitude: -122.314194
            )
        ),
        TransitStationPair(
            name: "University of Washington Station",
            northboundStop: TransitStation(
                stopID: "40_99605",
                name: "University of Washington Station",
                subtitle: "Toward Lynnwood City Center",
                latitude: 47.650312,
                longitude: -122.303736
            ),
            southboundStop: TransitStation(
                stopID: "40_99604",
                name: "University of Washington Station",
                subtitle: "Toward Downtown Redmond",
                latitude: 47.649349,
                longitude: -122.303795
            )
        ),
        TransitStationPair(
            name: "Capitol Hill Station",
            northboundStop: TransitStation(
                stopID: "40_99603",
                name: "Capitol Hill Station",
                subtitle: "Toward Lynnwood City Center",
                latitude: 47.619621,
                longitude: -122.320038
            ),
            southboundStop: TransitStation(
                stopID: "40_99610",
                name: "Capitol Hill Station",
                subtitle: "Toward Downtown Redmond",
                latitude: 47.61956,
                longitude: -122.320389
            )
        ),
        TransitStationPair(
            name: "Westlake Station",
            northboundStop: TransitStation(
                stopID: "40_1121",
                name: "Westlake Station",
                subtitle: "Toward Lynnwood City Center",
                latitude: 47.611759,
                longitude: -122.335785
            ),
            southboundStop: TransitStation(
                stopID: "40_1108",
                name: "Westlake Station",
                subtitle: "Toward Downtown Redmond",
                latitude: 47.61145,
                longitude: -122.337532
            )
        ),
        TransitStationPair(
            name: "Symphony Station",
            northboundStop: TransitStation(
                stopID: "40_565",
                name: "Symphony Station",
                subtitle: "Toward Lynnwood City Center",
                latitude: 47.608246,
                longitude: -122.336166
            ),
            southboundStop: TransitStation(
                stopID: "40_455",
                name: "Symphony Station",
                subtitle: "Toward Downtown Redmond",
                latitude: 47.607246,
                longitude: -122.335754
            )
        ),
        TransitStationPair(
            name: "Pioneer Square Station",
            northboundStop: TransitStation(
                stopID: "40_532",
                name: "Pioneer Square Station",
                subtitle: "Toward Lynnwood City Center",
                latitude: 47.603199,
                longitude: -122.331581
            ),
            southboundStop: TransitStation(
                stopID: "40_501",
                name: "Pioneer Square Station",
                subtitle: "Toward Downtown Redmond",
                latitude: 47.602139,
                longitude: -122.331055
            )
        ),
        TransitStationPair(
            name: "International District/Chinatown Station",
            northboundStop: TransitStation(
                stopID: "40_621",
                name: "International District/Chinatown Station",
                subtitle: "Toward Lynnwood City Center",
                latitude: 47.598438,
                longitude: -122.32782
            ),
            southboundStop: TransitStation(
                stopID: "40_623",
                name: "International District/Chinatown Station",
                subtitle: "Toward Downtown Redmond",
                latitude: 47.59766,
                longitude: -122.328217
            )
        ),
        TransitStationPair(
            name: "Judkins Park",
            northboundStop: TransitStation(
                stopID: "40_E01-T1",
                name: "Judkins Park",
                subtitle: "Toward Lynnwood City Center",
                latitude: 47.590311,
                longitude: -122.304989
            ),
            southboundStop: TransitStation(
                stopID: "40_E01-T2",
                name: "Judkins Park",
                subtitle: "Toward Downtown Redmond",
                latitude: 47.590281,
                longitude: -122.303603
            )
        ),
        TransitStationPair(
            name: "Mercer Island",
            northboundStop: TransitStation(
                stopID: "40_E07-T1",
                name: "Mercer Island",
                subtitle: "Toward Lynnwood City Center",
                latitude: 47.588413,
                longitude: -122.233786
            ),
            southboundStop: TransitStation(
                stopID: "40_E07-T2",
                name: "Mercer Island",
                subtitle: "Toward Downtown Redmond",
                latitude: 47.588003,
                longitude: -122.232737
            )
        ),
        TransitStationPair(
            name: "South Bellevue",
            northboundStop: TransitStation(
                stopID: "40_E09-T1",
                name: "South Bellevue",
                subtitle: "Toward Lynnwood City Center",
                latitude: 47.58621,
                longitude: -122.190201
            ),
            southboundStop: TransitStation(
                stopID: "40_E09-T2",
                name: "South Bellevue",
                subtitle: "Toward Downtown Redmond",
                latitude: 47.586932,
                longitude: -122.190604
            )
        ),
        TransitStationPair(
            name: "Bellevue Downtown",
            northboundStop: TransitStation(
                stopID: "40_E15-T1",
                name: "Bellevue Downtown",
                subtitle: "Toward Lynnwood City Center",
                latitude: 47.615285,
                longitude: -122.192531
            ),
            southboundStop: TransitStation(
                stopID: "40_E15-T2",
                name: "Bellevue Downtown",
                subtitle: "Toward Downtown Redmond",
                latitude: 47.615183,
                longitude: -122.191303
            )
        ),
        TransitStationPair(
            name: "Wilburton",
            northboundStop: TransitStation(
                stopID: "40_E19-T1",
                name: "Wilburton",
                subtitle: "Toward Lynnwood City Center",
                latitude: 47.617909,
                longitude: -122.183806
            ),
            southboundStop: TransitStation(
                stopID: "40_E19-T2",
                name: "Wilburton",
                subtitle: "Toward Downtown Redmond",
                latitude: 47.618229,
                longitude: -122.183687
            )
        ),
        TransitStationPair(
            name: "Spring District",
            northboundStop: TransitStation(
                stopID: "40_E21-T1",
                name: "Spring District",
                subtitle: "Toward Lynnwood City Center",
                latitude: 47.623772,
                longitude: -122.178901
            ),
            southboundStop: TransitStation(
                stopID: "40_E21-T2",
                name: "Spring District",
                subtitle: "Toward Downtown Redmond",
                latitude: 47.623776,
                longitude: -122.178239
            )
        ),
        TransitStationPair(
            name: "Overlake Village",
            northboundStop: TransitStation(
                stopID: "40_E25-T1",
                name: "Overlake Village",
                subtitle: "Toward Lynnwood City Center",
                latitude: 47.636151,
                longitude: -122.139236
            ),
            southboundStop: TransitStation(
                stopID: "40_E25-T2",
                name: "Overlake Village",
                subtitle: "Toward Downtown Redmond",
                latitude: 47.636622,
                longitude: -122.138361
            )
        ),
        TransitStationPair(
            name: "Redmond Technology",
            northboundStop: TransitStation(
                stopID: "40_E27-T1",
                name: "Redmond Technology",
                subtitle: "Toward Lynnwood City Center",
                latitude: 47.644424,
                longitude: -122.133556
            ),
            southboundStop: TransitStation(
                stopID: "40_E27-T2",
                name: "Redmond Technology",
                subtitle: "Toward Downtown Redmond",
                latitude: 47.645199,
                longitude: -122.133673
            )
        ),
        TransitStationPair(
            name: "Marymoor Village",
            northboundStop: TransitStation(
                stopID: "40_E29-T1",
                name: "Marymoor Village",
                subtitle: "Toward Lynnwood City Center",
                latitude: 47.667166,
                longitude: -122.110398
            ),
            southboundStop: TransitStation(
                stopID: "40_E29-T2",
                name: "Marymoor Village",
                subtitle: "Toward Downtown Redmond",
                latitude: 47.667381,
                longitude: -122.109118
            )
        ),
        TransitStationPair(
            name: "Downtown Redmond",
            northboundStop: TransitStation(
                stopID: "40_E31-T1",
                name: "Downtown Redmond",
                subtitle: "Toward Lynnwood City Center",
                latitude: 47.671467,
                longitude: -122.117864
            ),
            southboundStop: TransitStation(
                stopID: "40_E31-T2",
                name: "Downtown Redmond",
                subtitle: "Toward Downtown Redmond",
                latitude: 47.671788,
                longitude: -122.118952
            )
        ),
    ]

    nonisolated static func station(for stopID: String) -> TransitStation? {
        stopByID[stopID]
    }

    nonisolated static func stationPair(id: String) -> TransitStationPair? {
        stationPairByID[id]
    }

    nonisolated static func stationPair(containing stopID: String) -> TransitStationPair? {
        stationPairByStopID[stopID]
    }
}

enum StationPlatformLayout: String, Codable, Hashable, Sendable {
    case centerIsland
    case sidePlatforms

    var displayTitle: String {
        switch self {
        case .centerIsland:
            return "Center Island Platform"
        case .sidePlatforms:
            return "Split Side Platforms"
        }
    }

    var compactTitle: String {
        switch self {
        case .centerIsland:
            return "Island Plat"
        case .sidePlatforms:
            return "Side Plats"
        }
    }
}

struct TransitStationPair: Identifiable, Hashable, Codable, Sendable {
    let name: String
    let northboundStop: TransitStation
    let southboundStop: TransitStation

    nonisolated init(
        name: String,
        northboundStop: TransitStation,
        southboundStop: TransitStation
    ) {
        self.name = name
        self.northboundStop = northboundStop
        self.southboundStop = southboundStop
    }

    nonisolated var id: String { name }

    nonisolated private static let sidePlatformStationIDs: Set<String> = [
        "Shoreline North/185th",
        "Shoreline South/148th",
        "Westlake Station",
        "Symphony Station",
        "Pioneer Square Station",
        "International District/Chinatown Station",
        "SODO Station",
        "Mount Baker Station",
        "Columbia City Station",
        "Othello Station",
        "Tukwila International Boulevard Station",
        "Star Lake Station",
        "South Bellevue",
        "Bellevue Downtown",
        "Wilburton",
        "Spring District",
        "Overlake Village",
    ]

    /// Physical Sound Transit platform configuration for this station.
    nonisolated var platformLayout: StationPlatformLayout {
        Self.sidePlatformStationIDs.contains(id) ? .sidePlatforms : .centerIsland
    }

    nonisolated var centerCoordinate: CLLocationCoordinate2D? {
        switch (northboundStop.latitude, northboundStop.longitude, southboundStop.latitude, southboundStop.longitude) {
        case let (nLat?, nLon?, sLat?, sLon?):
            return CLLocationCoordinate2D(latitude: (nLat + sLat) * 0.5, longitude: (nLon + sLon) * 0.5)
        case let (nLat?, nLon?, _, _):
            return CLLocationCoordinate2D(latitude: nLat, longitude: nLon)
        case let (_, _, sLat?, sLon?):
            return CLLocationCoordinate2D(latitude: sLat, longitude: sLon)
        default:
            return nil
        }
    }

    nonisolated var location: CLLocation? {
        guard let coord = centerCoordinate else {
            return nil
        }
        return CLLocation(latitude: coord.latitude, longitude: coord.longitude)
    }

    nonisolated func station(for stopID: String) -> TransitStation? {
        if northboundStop.stopID == stopID {
            return northboundStop
        }

        if southboundStop.stopID == stopID {
            return southboundStop
        }

        return nil
    }

    nonisolated func contains(stopID: String) -> Bool {
        northboundStop.stopID == stopID || southboundStop.stopID == stopID
    }

    nonisolated func distance(from location: CLLocation) -> CLLocationDistance {
        guard let coord = centerCoordinate else {
            return .greatestFiniteMagnitude
        }
        return CLLocation(latitude: coord.latitude, longitude: coord.longitude).distance(from: location)
    }
    
    // MARK: - Line membership helpers
    /// Returns true if this station pair belongs to the 1 Line dataset.
    nonisolated var isOnLine1: Bool {
        TransitStation.line1StationIDSet.contains(id)
    }
    /// Returns true if this station pair belongs to the 2 Line dataset.
    nonisolated var isOnLine2: Bool {
        TransitStation.line2StationIDSet.contains(id)
    }

    nonisolated var directionSummaryText: String {
        if isOnLine2 && !isOnLine1 {
            return "Toward Lynnwood / Toward Downtown Redmond"
        }
        if isOnLine1 && isOnLine2 {
            return "Toward Lynnwood / Toward Federal Way & Redmond"
        }
        return "Toward Lynnwood / Toward Federal Way"
    }

    nonisolated static func nearestLine1Pair(to location: CLLocation) -> TransitStationPair? {
        TransitStation.line1StationPairs.min { lhs, rhs in
            lhs.distance(from: location) < rhs.distance(from: location)
        }
    }

    nonisolated static func nearestStationPair(to location: CLLocation, for method: TransitMethod) -> TransitStationPair? {
        TransitStation.stationPairs(for: method).min { lhs, rhs in
            lhs.distance(from: location) < rhs.distance(from: location)
        }
    }
}
