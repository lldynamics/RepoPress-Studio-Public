import PublishingWorkbenchCore
import SwiftUI

struct TokenDeploymentDefaultsFieldVisibility: Equatable {
  let showsProjectID: Bool
  let showsAccountID: Bool
  let showsStatusEndpointURL: Bool
  let showsStatusEndpointUsesToken: Bool

  init(provider: DeploymentProvider, statusEndpointURL: String) {
    switch provider {
    case .githubPages, .gitlabPages, .custom:
      showsProjectID = false
      showsAccountID = false
    case .netlify:
      showsProjectID = true
      showsAccountID = false
    case .vercel, .cloudflarePages:
      showsProjectID = true
      showsAccountID = true
    }
    showsStatusEndpointURL =
      provider == .custom || !statusEndpointURL.trimmedForPublishing.isEmpty
    showsStatusEndpointUsesToken = provider == .custom
  }
}

struct TokenDeploymentDefaultsSection: View {
  let deploymentProvider: DeploymentProvider
  let deploymentProviderBinding: Binding<DeploymentProvider>
  let deploymentProviderDisplayName: String
  let deploymentProviderDetail: String
  let deploymentSiteURL: Binding<String>
  let deploymentSiteURLDisplayValue: String
  let deploymentStatusEndpointURL: Binding<String>
  let deploymentStatusEndpointURLDisplayValue: String
  let deploymentStatusEndpointUsesTokenBinding: Binding<Bool>
  let deploymentProjectID: Binding<String>
  let deploymentProjectIDDisplayValue: String
  let deploymentAccountID: Binding<String>
  let deploymentAccountIDDisplayValue: String

  var body: some View {
    let visibility = TokenDeploymentDefaultsFieldVisibility(
      provider: deploymentProvider,
      statusEndpointURL: deploymentStatusEndpointURL.wrappedValue
    )

    Section("部署平台") {
      Picker("平台", selection: deploymentProviderBinding) {
        ForEach(DeploymentProvider.allCases) { provider in
          Text(provider.localizedDisplayName).tag(provider)
        }
      }
      .accessibilityLabel("部署状态平台")
      .accessibilityValue(deploymentProviderDisplayName)

      TextField("站点 URL", text: deploymentSiteURL)
        .accessibilityLabel("站点 URL")
        .accessibilityValue(deploymentSiteURLDisplayValue)

      if visibility.showsStatusEndpointURL {
        TextField("状态端点 URL", text: deploymentStatusEndpointURL)
          .accessibilityLabel("状态端点 URL")
          .accessibilityValue(deploymentStatusEndpointURLDisplayValue)
      }

      if visibility.showsStatusEndpointUsesToken {
        Toggle("状态端点使用部署访问令牌", isOn: deploymentStatusEndpointUsesTokenBinding)
          .accessibilityLabel("状态端点使用部署访问令牌")
          .accessibilityValue(deploymentStatusEndpointUsesTokenBinding.wrappedValue ? "开启" : "关闭")
      }

      if visibility.showsProjectID {
        TextField(projectFieldTitle, text: deploymentProjectID)
          .accessibilityLabel("部署项目或 Site ID")
          .accessibilityValue(deploymentProjectIDDisplayValue)
      }

      if visibility.showsAccountID {
        TextField(accountFieldTitle, text: deploymentAccountID)
          .accessibilityLabel("部署账号、Team 或 Account ID")
          .accessibilityValue(deploymentAccountIDDisplayValue)
      }

      Text(deploymentProviderDetail)
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
    }
  }

  private var projectFieldTitle: String {
    switch deploymentProvider {
    case .netlify:
      return String(localized: "Site ID")
    case .vercel:
      return String(localized: "Project ID")
    case .cloudflarePages:
      return String(localized: "Pages 项目")
    case .githubPages, .gitlabPages, .custom:
      return String(localized: "部署项目 / Site ID")
    }
  }

  private var accountFieldTitle: String {
    switch deploymentProvider {
    case .vercel:
      return String(localized: "Team ID")
    case .cloudflarePages:
      return String(localized: "Account ID")
    case .githubPages, .gitlabPages, .netlify, .custom:
      return String(localized: "部署账号 / Team / Account ID")
    }
  }
}
