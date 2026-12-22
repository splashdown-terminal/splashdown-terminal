import SplashdownCore
import SplashdownUI

LaunchEnvironment.dropSocketStandardIO()

MainActor.assumeIsolated { SplashdownApplication.run() }
