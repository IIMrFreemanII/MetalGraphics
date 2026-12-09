import Foundation
import ImmediateUI
import MetalGraphicsCore

/// The chat group's components (the Renderer's agent chat), with the retained Storybook's
/// component, story and arg names, in its order.
enum ChatStories {
  static func register(_ builder: inout CatalogBuilder) {
    ChatMessageStory.register(&builder)
    MarkdownTextStory.register(&builder)
    ThinkingBlockStory.register(&builder)
    ToolCallCardStory.register(&builder)
    PlanChecklistStory.register(&builder)
    DiffViewStory.register(&builder)
    ApprovalCardStory.register(&builder)
    ChoiceCardStory.register(&builder)
    InlinePromptStory.register(&builder)
    ChatComposerStory.register(&builder)
    ReferenceChipStory.register(&builder)
    MentionPopupStory.register(&builder)
  }
}
