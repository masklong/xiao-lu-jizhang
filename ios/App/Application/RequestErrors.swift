import Foundation

extension SpaceClient {
    // 只展示本地业务错误，不直接回显外部服务的错误正文。
    static func failure(_ status: Int, path: String, method: String) -> Failure {
        if path == "copies" {
            switch status {
            case 409: return Failure("目标已有此副本或记录编号冲突。请核对目标账本，勿重复提交。")
            case 412: return Failure("目标或权限已变化。请重新选择本机账本预览。")
            case 400, 413, 422: return Failure("副本超限或关联记录无效。请核对源账本和目标空间。")
            default: break
            }
        }
        if path.hasPrefix("family/") && status == 412 { return Failure("成员或资料已变化，请返回家庭重新核对。") }
        if path.hasPrefix("account/") && status == 403 { return Failure("密码或个人恢复密钥无效，请重新核对。") }
        if path == "workspace/todos" || path == "todos" {
            switch status {
            case 409: return Failure("待办已处理或计划已变化，请返回列表核对最新记录。")
            case 404: return Failure("找不到待办服务或关联记录，请检查服务版本、账本和账户。")
            case 422: return Failure("账本、账户或支出分类已不可用，请重新选择。")
            default: break
            }
        }
        if path.hasPrefix("excel") {
            switch status {
            case 400: return Failure("请使用导出的 Excel 模板，核对表名、编号、日期和金额，移除公式。")
            case 409: return Failure("编号、名称、图标或预算与现有数据冲突，未导入。请核对文件。")
            case 412: return Failure("预览后账本已变化，请重新选择文件并预览。")
            case 413: return Failure("文件超过 8 MB、2 万行或解压大小限制。")
            case 422: return Failure("请核对分类、账户类型和归档状态，未导入。")
            default: break
            }
        }
        if status == 422 && path.hasPrefix("workspace/entries") {
            return Failure("请刷新后核对收支分类和关联账户。有二级分类的支出需选择二级。")
        }
        if status == 422 && path.hasPrefix("workspace/budgets") {
            return Failure("请刷新后核对支出分类和账本状态。")
        }
        if path == "workspace/catalog" {
            if status == 422 { return Failure("请检查一级分类、子分类或已关联的账目，使用中的项目只能更换图标。") }
            if status == 409 { return Failure("名称重复或账本已更新，请刷新后核对。") }
        }
        switch status {
        case 401, 403:
            switch path {
            case "create": return Failure("请升级记账服务后再创建家庭")
            case "login": return Failure("账号或密码不正确")
            case "join", "spaces/join": return Failure("邀请码无效或已更新，请向创建人索取新码")
            case "recover": return Failure("恢复码无效或已更新，请检查后重试")
            default: return Failure("当前成员没有此操作权限")
            }
        case 404:
            if path == "workspace" { return Failure("服务端尚未支持多账本，请先升级记账服务") }
            if path == "workspace/budgets/copy" { return Failure("上一期没有可复制的预算，请刷新后核对") }
            return Failure("未找到记录或成员，请刷新后重试；也请核对服务器地址")
        case 409, 428:
            if path.hasPrefix("spaces/") { return Failure("家庭已关联，请返回个人设置并下拉刷新。") }
            if path == "register" { return Failure("账号已注册，请直接登录") }
            if path == "me" { return Failure("请先移除其他成员，再注销并删除家庭账本") }
            if path == "workspace/books" || path == "workspace/accounts" {
                return Failure("名称已使用或记录已存在，请刷新后核对")
            }
            if path.hasPrefix("workspace/budgets") { return Failure("该期预算已存在或被修改，请刷新后核对") }
            if path == "workspace/movements" { return Failure("账户余额已变动或记录已存在，请刷新后重新核对") }
            if path == "workspace/entries" { return Failure("这笔记录已存在，请先刷新账本核对") }
            return Failure("记录已被家人修改，请关闭编辑页并刷新后重试")
        case 412:
            return Failure("账本已有变化，本次未删除。请重新查看注销范围。")
        case 429:
            return Failure("操作频繁，请稍后再试")
        case 422:
            if method == "DELETE" { return Failure("仍有关联记录，无法删除，请保留或归档") }
            return Failure("请检查账本和账户是否已归档，刷新后再试")
        case 400, 413:
            return Failure("请检查填写内容和长度")
        default:
            return unavailable(method)
        }
    }
}
