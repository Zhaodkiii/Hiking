//
//  WGS84Convert.swift
//  MapPathRecord
//
//  Created by 話 on 2024/1/19.
//

import Foundation

import CoreLocation
nonisolated struct WGS84Convert {
    /// 将 WGS-84 坐标转换为 GCJ-02 坐标
    ///
    /// - Parameter wgs84Coordinate: 待转换的 WGS-84 坐标 CLLocationCoordinate2D
    /// - Returns: 转换后的 GCJ-02 坐标 CLLocationCoordinate2D
    func wgs84ToGCJ02(wgs84Coordinate: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
        let a = 6378245.0
        let ee = 0.00669342162296594323

        // 坐标转换闭包
        let transform = { (lat: Double, lon: Double) -> CLLocationCoordinate2D in
            var dLat = self.transformLat(x: lon - 105.0, y: lat - 35.0)
            var dLon = self.transformLon(x: lon - 105.0, y: lat - 35.0)
            let radLat = lat / 180.0 * Double.pi
            var magic = sin(radLat)
            magic = 1 - ee * magic * magic
            let sqrtMagic = sqrt(magic)
            dLat = (dLat * 180.0) / ((a * (1 - ee)) / (magic * sqrtMagic) * Double.pi)
            dLon = (dLon * 180.0) / (a / sqrtMagic * cos(radLat) * Double.pi)
            return CLLocationCoordinate2D(latitude: lat + dLat, longitude: lon + dLon)
        }

        // 应用坐标转换并返回新的 GCJ-02 坐标
        return transform(wgs84Coordinate.latitude, wgs84Coordinate.longitude)
    }

    /// 纬度偏移转换
    func transformLat(x: Double, y: Double) -> Double {
        let pi = Double.pi
        var ret = -100.0 + 2.0 * x + 3.0 * y + 0.2 * y * y + 0.1 * x * y + 0.2 * sqrt(fabs(x))
        ret += (20.0 * sin(6.0 * x * pi) + 20.0 * sin(2.0 * x * pi)) * 2.0 / 3.0
        ret += (20.0 * sin(y * pi) + 40.0 * sin(y / 3.0 * pi)) * 2.0 / 3.0
        ret += (160.0 * sin(y / 12.0 * pi) + 320 * sin(y * pi / 30.0)) * 2.0 / 3.0
        return ret
    }

    /// 经度偏移转换
    func transformLon(x: Double, y: Double) -> Double {
        let pi = Double.pi
        var ret = 300.0 + x + 2.0 * y + 0.1 * x * x + 0.1 * x * y + 0.1 * sqrt(fabs(x))
        ret += (20.0 * sin(6.0 * x * pi) + 20.0 * sin(2.0 * x * pi)) * 2.0 / 3.0
        ret += (20.0 * sin(x * pi) + 40.0 * sin(x / 3.0 * pi)) * 2.0 / 3.0
        ret += (150.0 * sin(x / 12.0 * pi) + 300.0 * sin(x / 30.0 * pi)) * 2.0 / 3.0
        return ret
    }

}
