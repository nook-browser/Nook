// Licensed under GPL-3.0. See LICENSE.
//
//  DownloadIndicator.swift
//  Nook
//
//  Created by Maciek Bagiński on 13/09/2025.
//

import SwiftUI
import NookDesign

struct DownloadIndicator: View {
    @EnvironmentObject var browserManager: BrowserManager

    var currentDownload: Download? {
        browserManager.downloadManager.activeDownloads
            .filter { $0.state == .downloading }
            .max { $0.startDate < $1.startDate }
    }

    var body: some View {
        ZStack {
            if let download = currentDownload {
                Circle()
                    .stroke(Color.secondary.opacity(0.4), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: download.progress)
                    .stroke(Color.primary, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(NookDesign.Motion.standard, value: download.progress)
            }
        }
        .padding(1)
        .animation(NookDesign.Motion.spring, value: currentDownload?.id)
        .allowsHitTesting(false)
    }
}

struct CircularProgressView: View {
    let progress: Double

    var body: some View {
        ZStack {
            Circle()
                .fill(.clear)
                .frame(width: 20, height: 20)
            Image(systemName: "arrow.down")
                .font(NookDesign.Font.caption)
                .foregroundStyle(Color.primary)
                .frame(width: 20, height: 20)

            Circle()
                .stroke(
                    Color.secondary.opacity(0.4),
                    lineWidth: 4
                )
                .frame(width: 20, height: 20)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(
                    Color.primary,
                    style: StrokeStyle(
                        lineWidth: 3,
                        lineCap: .round
                    )
                )
                .rotationEffect(.degrees(-90))
                .animation(NookDesign.Motion.standard, value: progress)
                .frame(width: 20, height: 20)
        }
    }
}
