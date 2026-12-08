//
//  String.swift
//  SwiftImgui
//
//  Created by Nikolay Diahovets on 20.01.2023.
//

import Foundation

extension String {
  package var uint32: [UInt32] {
    unicodeScalars.map(\.value)
  }

  package init(values: [UInt32]) {
    self = String(values.map { Character(Unicode.Scalar($0)!) })
  }

  package init(values: inout [UInt32]) {
    self = String(values.map { Character(Unicode.Scalar($0)!) })
  }
}
