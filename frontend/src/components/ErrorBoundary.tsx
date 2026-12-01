import { Component, type ErrorInfo, type ReactNode } from 'react'

interface Props {
  children: ReactNode
}

interface State {
  hasError: boolean
  message: string
}

export class ErrorBoundary extends Component<Props, State> {
  state: State = { hasError: false, message: '' }

  static getDerivedStateFromError(error: Error): State {
    return { hasError: true, message: error?.message || 'Unexpected interface error' }
  }

  componentDidCatch(error: Error, info: ErrorInfo) {
    console.error('SignForge UI ErrorBoundary caught:', error, info)
  }

  render() {
    if (!this.state.hasError) {
      return this.props.children
    }
    const savedLang =
      typeof window !== 'undefined' ? window.localStorage.getItem('signforge_lang') : null
    const isAr =
      savedLang === 'ar' ||
      (savedLang === null &&
        typeof document !== 'undefined' &&
        document.documentElement.lang !== 'en')
    return (
      <div
        dir={isAr ? 'rtl' : 'ltr'}
        className="min-h-screen bg-[#141415] text-[#ededed] flex items-center justify-center p-6"
      >
        <div className="max-w-md w-full bg-[#1a1a1c] border border-[#2a2a2e] rounded-xl p-6 space-y-4">
          <div className="text-base font-semibold">
            {isAr ? 'حدث خطأ غير متوقع في الواجهة' : 'Unexpected UI Error'}
          </div>
          <p
            dir="ltr"
            className="text-xs text-[#a1a1aa] font-mono break-words text-start bg-[#111113] border border-[#27272a] rounded-lg p-3"
          >
            {this.state.message}
          </p>
          <button
            type="button"
            onClick={() => window.location.reload()}
            className="px-4 py-2 rounded-lg bg-[#2563eb] hover:bg-[#1d4ed8] text-white text-sm font-medium transition-colors"
          >
            {isAr ? 'إعادة تحميل SignForge' : 'Reload SignForge'}
          </button>
        </div>
      </div>
    )
  }
}
