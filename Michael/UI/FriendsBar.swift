import SwiftUI

/// FriendsBar is the strip of friend avatars at the bottom of the map, with
/// one avatar per friend, a divider, and a button to add a friend.
struct FriendsBar: View {
    var friends: [FriendItem]
    var selectedFriendID: Int64?
    var onSelect: (Int64) -> Void
    var onAddFriend: () -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(friends) { item in
                    Button {
                        onSelect(item.id)
                    } label: {
                        AvatarView(username: item.friend.user.username, photo: item.avatar, diameter: 40)
                            .shadow(color: Color.black.opacity(0.25), radius: 3, y: 2)
                            .overlay {
                                if item.id == selectedFriendID {
                                    Circle()
                                        .stroke(Color.zoodBlue, lineWidth: 2)
                                        .frame(width: 46, height: 46)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("friend." + item.friend.user.username)
                }

                Rectangle()
                    .fill(Color.divider)
                    .frame(width: 1, height: 40)

                Button {
                    onAddFriend()
                } label: {
                    Image(systemName: "person.badge.plus")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color.zoodBlue)
                        .frame(width: 40, height: 40)
                        .background(Color.surfaceHigh, in: Circle())
                        .shadow(color: Color.black.opacity(0.25), radius: 3, y: 2)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Add friend"))
            }
            .padding(.horizontal, 14)
            .frame(height: 64)
        }
        // The background reaches the screen's edges, including the strip
        // that iPhone Duo's status bar takes down the right side.
        .background(Color.surface.ignoresSafeArea(edges: [.bottom, .horizontal]))
    }
}
