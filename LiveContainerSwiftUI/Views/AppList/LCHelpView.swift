//
//  LCHelpView.swift
//  LiveContainerSwiftUI
//
//  Created by s s on 2025/1/4.
//

import SwiftUI

struct LCHelpView : View {
    @Binding var isPresent : Bool
    // RafiSign batch 2 (pass 2d): Help no longer opens the upstream
    // LiveContainer docs site; it opens the owner's site. The real
    // student-facing help is the in-app guide (RafiSignGuideView).
    @State var helpURL = URL(string: "https://dev-rafi.me")!
    
    var body: some View {
        SafariView(url: $helpURL)
    }
}
